#include "cod3/gs.hpp"
#include "cod3/metal_renderer.hpp"
#include "cod3/savestate.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <new>
#include <vector>
#if defined(__aarch64__)
#include <arm_neon.h>
#endif

namespace cod3 {

namespace {

// ============================================================================
// PS2 GS Hardware Swizzle Tables (PS2 GS User's Manual Section 4.2)
// Every page is 8192 bytes (32 blocks of 256 bytes; 4 columns of 64 bytes/block).
// ============================================================================

constexpr int kBlockCT32[4][8] = {
    { 0,  1,  4,  5, 16, 17, 20, 21},
    { 2,  3,  6,  7, 18, 19, 22, 23},
    { 8,  9, 12, 13, 24, 25, 28, 29},
    {10, 11, 14, 15, 26, 27, 30, 31},
};

constexpr int kBlockZ32[4][8] = {
    {24, 25, 28, 29,  8,  9, 12, 13},
    {26, 27, 30, 31, 10, 11, 14, 15},
    {16, 17, 20, 21,  0,  1,  4,  5},
    {18, 19, 22, 23,  2,  3,  6,  7},
};

constexpr int kBlockCT16[8][4] = {
    { 0,  2,  8, 10}, { 1,  3,  9, 11},
    { 4,  6, 12, 14}, { 5,  7, 13, 15},
    {16, 18, 24, 26}, {17, 19, 25, 27},
    {20, 22, 28, 30}, {21, 23, 29, 31},
};

constexpr int kBlockCT16S[8][4] = {
    { 0,  2, 16, 18}, { 1,  3, 17, 19},
    { 8, 10, 24, 26}, { 9, 11, 25, 27},
    { 4,  6, 20, 22}, { 5,  7, 21, 23},
    {12, 14, 28, 30}, {13, 15, 29, 31},
};

constexpr int kBlockZ16[8][4] = {
    {24, 26, 16, 18}, {25, 27, 17, 19},
    {28, 30, 20, 22}, {29, 31, 21, 23},
    { 8, 10,  0,  2}, { 9, 11,  1,  3},
    {12, 14,  4,  6}, {13, 15,  5,  7},
};

constexpr int kBlockZ16S[8][4] = {
    {24, 26,  8, 10}, {25, 27,  9, 11},
    {16, 18,  0,  2}, {17, 19,  1,  3},
    {28, 30, 12, 14}, {29, 31, 13, 15},
    {20, 22,  4,  6}, {21, 23,  5,  7},
};

constexpr int kCol32[2][8] = {
    {0, 1, 4, 5,  8,  9, 12, 13},
    {2, 3, 6, 7, 10, 11, 14, 15},
};

constexpr int kCol16[2][16] = {
    {0, 2,  8, 10, 16, 18, 24, 26, 1, 3,  9, 11, 17, 19, 25, 27},
    {4, 6, 12, 14, 20, 22, 28, 30, 5, 7, 13, 15, 21, 23, 29, 31},
};

constexpr int kColIndexedWord[2][2][8] = {
    {
        {0, 1, 4, 5,  8,  9, 12, 13},
        {2, 3, 6, 7, 10, 11, 14, 15},
    },
    {
        { 8,  9, 12, 13, 0, 1, 4, 5},
        {10, 11, 14, 15, 2, 3, 6, 7},
    },
};

struct SwizzleTables {
    uint16_t ct32[32][64]{};
    uint16_t z32[32][64]{};
    uint16_t ct16[64][64]{};
    uint16_t ct16s[64][64]{};
    uint16_t z16[64][64]{};
    uint16_t z16s[64][64]{};
    uint16_t t8[64][128]{};
    uint16_t t4_nibble[128][128]{};
    uint16_t t4_byte[128][128]{};
    // Direct CSM1 CLUT byte-offset tables inside page 0 (eliminates per-entry read_pixel32 in load_clut!)
    uint16_t clut8_ct32[256]{};
    uint16_t clut8_ct16[256]{};
    uint16_t clut8_ct16s[256]{};
    uint16_t clut4_ct32[16]{};
    uint16_t clut4_ct16[16]{};
    uint16_t clut4_ct16s[16]{};

    SwizzleTables() {
        for (int y = 0; y < 32; ++y) {
            for (int x = 0; x < 64; ++x) {
                const int col = (y & 7) >> 1;
                const int in_blk = col * 64 + kCol32[y & 1][x & 7] * 4;
                ct32[y][x] = static_cast<uint16_t>(kBlockCT32[y >> 3][x >> 3] * 256 + in_blk);
                z32[y][x]  = static_cast<uint16_t>(kBlockZ32[y >> 3][x >> 3] * 256 + in_blk);
            }
        }
        for (int y = 0; y < 64; ++y) {
            for (int x = 0; x < 64; ++x) {
                const int col = (y & 7) >> 1;
                const int in_blk = col * 64 + kCol16[y & 1][x & 15] * 2;
                ct16[y][x]  = static_cast<uint16_t>(kBlockCT16[y >> 3][x >> 4] * 256 + in_blk);
                ct16s[y][x] = static_cast<uint16_t>(kBlockCT16S[y >> 3][x >> 4] * 256 + in_blk);
                z16[y][x]   = static_cast<uint16_t>(kBlockZ16[y >> 3][x >> 4] * 256 + in_blk);
                z16s[y][x]  = static_cast<uint16_t>(kBlockZ16S[y >> 3][x >> 4] * 256 + in_blk);
            }
        }
        for (int y = 0; y < 64; ++y) {
            for (int x = 0; x < 128; ++x) {
                const int blk = kBlockCT32[(y >> 4) & 3][(x >> 4) & 7];
                const int col = (y & 15) >> 2;
                const int wy = y & 3;
                const int tbl = ((wy >> 1) & 1) ^ (col & 1);
                const int byte_lane = ((x & 8) >> 2) | ((wy >> 1) & 1);
                t8[y][x] = static_cast<uint16_t>(
                    blk * 256 + col * 64 + kColIndexedWord[tbl][wy & 1][x & 7] * 4 + byte_lane);
            }
        }
        for (int y = 0; y < 128; ++y) {
            for (int x = 0; x < 128; ++x) {
                const int blk = kBlockCT16[(y >> 4) & 7][(x >> 5) & 3];
                const int col = (y & 15) >> 2;
                const int wy = y & 3;
                const int tbl = ((wy >> 1) & 1) ^ (col & 1);
                const int nib = ((x & 0x18) >> 2) | ((wy >> 1) & 1);
                const int byte_off = blk * 256 + col * 64 + kColIndexedWord[tbl][wy & 1][x & 7] * 4;
                t4_nibble[y][x] = static_cast<uint16_t>(byte_off * 2 + nib);
                t4_byte[y][x]   = static_cast<uint16_t>(byte_off + (nib >> 1));
            }
        }
        for (int i = 0; i < 256; ++i) {
            const int j = (i & ~0x18) | ((i & 0x08) << 1) | ((i & 0x10) >> 1);
            const int cx = j & 15;
            const int cy = j >> 4;
            clut8_ct32[i]  = ct32[cy][cx];
            clut8_ct16[i]  = ct16[cy][cx];
            clut8_ct16s[i] = ct16s[cy][cx];
        }
        for (int i = 0; i < 16; ++i) {
            const int cx = i & 7;
            const int cy = i >> 3;
            clut4_ct32[i]  = ct32[cy][cx];
            clut4_ct16[i]  = ct16[cy][cx];
            clut4_ct16s[i] = ct16s[cy][cx];
        }
    }
};

const SwizzleTables& swizzle_lut() noexcept {
    static const SwizzleTables kLut;
    return kLut;
}

inline uint32_t pages_per_row(uint32_t bw, uint32_t page_w) noexcept {
    const uint32_t w_px = (bw == 0 ? 1u : bw) * 64u;
    const uint32_t r = w_px / page_w;
    return r ? r : 1u;
}

inline uint32_t expand_rgba16(uint16_t c, uint64_t texa) noexcept {
    const uint32_t r = (c & 0x1Fu) << 3;
    const uint32_t g = ((c >> 5) & 0x1Fu) << 3;
    const uint32_t b = ((c >> 10) & 0x1Fu) << 3;
    const uint32_t ta0 = static_cast<uint32_t>(texa & 0xFFu);
    const uint32_t ta1 = static_cast<uint32_t>((texa >> 32) & 0xFFu);
    const bool aem = ((texa >> 15) & 1u) != 0u;
    uint32_t a;
    if (c & 0x8000u) {
        a = ta1;
    } else if (aem && (c & 0x7FFFu) == 0u) {
        a = 0u;
    } else {
        a = ta0;
    }
    return r | (g << 8) | (b << 16) | (a << 24);
}

inline uint32_t expand_rgba24(uint32_t raw24, uint64_t texa) noexcept {
    const uint32_t rgb = raw24 & 0x00FFFFFFu;
    const uint32_t ta0 = static_cast<uint32_t>(texa & 0xFFu);
    const bool aem = ((texa >> 15) & 1u) != 0u;
    const uint32_t a = (aem && rgb == 0u) ? 0u : ta0;
    return rgb | (a << 24);
}

// TEXFLUSH-delimited texture-cache snapshot key for COD3's in-place VQ codebook expansion
struct TexSnapKey {
    uint64_t epoch = 0;
    uint32_t tbp = 0;
    uint16_t tbw = 0;
    uint8_t  psm = 0;
    uint8_t  tw = 0;
    uint8_t  th = 0;
    bool operator==(const TexSnapKey& o) const noexcept {
        return epoch == o.epoch && tbp == o.tbp && tbw == o.tbw &&
               psm == o.psm && tw == o.tw && th == o.th;
    }
};

struct SnapSlot {
    TexSnapKey key{};
    uint8_t*   data = nullptr;
    size_t     cap = 0;
    uint64_t   content_hash = 0;
    bool       valid = false;

    ~SnapSlot() noexcept { std::free(data); }
    SnapSlot() noexcept = default;
    SnapSlot(const SnapSlot&) = delete;
    SnapSlot& operator=(const SnapSlot&) = delete;

    uint8_t* ensure(size_t n) noexcept {
        if (n > cap) {
            void* p = std::realloc(data, n);
            if (!p) return nullptr;
            data = static_cast<uint8_t*>(p);
            cap = n;
        }
        return data;
    }
};

inline uint64_t gs_hash_mix(uint64_t h, uint64_t v) noexcept {
    h ^= v + 0x9E3779B97F4A7C15ULL + (h << 6) + (h >> 2);
    return h;
}

inline uint64_t gs_hash_bytes(const void* ptr, size_t len, uint64_t seed = 0xCBF29CE484222325ULL) noexcept {
    const auto* p = static_cast<const uint8_t*>(ptr);
    uint64_t h = seed;
    size_t i = 0;
    if (len >= 32u) {
        uint64_t h0 = seed;
        uint64_t h1 = seed ^ 0x9E3779B97F4A7C15ULL;
        uint64_t h2 = seed ^ 0xBF58476D1CE4E5B9ULL;
        uint64_t h3 = seed ^ 0x94D049BB133111EBULL;
        for (; i + 32u <= len; i += 32u) {
            uint64_t w0, w1, w2, w3;
            std::memcpy(&w0, p + i + 0u,  8);
            std::memcpy(&w1, p + i + 8u,  8);
            std::memcpy(&w2, p + i + 16u, 8);
            std::memcpy(&w3, p + i + 24u, 8);
            h0 = gs_hash_mix(h0, w0);
            h1 = gs_hash_mix(h1, w1);
            h2 = gs_hash_mix(h2, w2);
            h3 = gs_hash_mix(h3, w3);
        }
        h = gs_hash_mix(gs_hash_mix(h0, h1), gs_hash_mix(h2, h3));
    }
    for (; i + 8u <= len; i += 8u) {
        uint64_t w;
        std::memcpy(&w, p + i, 8);
        h = gs_hash_mix(h, w);
    }
    for (; i < len; ++i) {
        h ^= p[i];
        h *= 0x100000001B3ULL;
    }
    return h;
}

struct VqMemoEntry {
    uint64_t snap_hash = 0;
    uint64_t clut_hash = 0;
    uint32_t dst_key   = 0xFFFFFFFFu;
    uint32_t src_uv_wh = 0;
    uint32_t ext_gen   = 0;
    uint32_t pad       = 0;
};

inline bool draw_state_equal(const GsDrawCall& a, const GsDrawCall& b) noexcept {
    return a.prim == b.prim &&
           a.ctx_idx == b.ctx_idx &&
           a.clut_snap_id == b.clut_snap_id &&
           a.texflush_epoch == b.texflush_epoch &&
           a.texa == b.texa &&
           a.fogcol == b.fogcol &&
           a.texclut == b.texclut &&
           a.scanmsk == b.scanmsk &&
           a.dimx == b.dimx &&
           a.dthe == b.dthe &&
           a.colclamp == b.colclamp &&
           a.pabe == b.pabe &&
           std::memcmp(&a.ctx, &b.ctx, sizeof(GsContext)) == 0;
}

} // namespace

// Direct per-Gs auxiliary state (zero TLS/mutex overhead + zero-malloc 16-slot VQ snap pool!)
struct GsExtras {
    uint32_t cbp0 = 0xFFFFFFFFu;
    uint32_t cbp1 = 0xFFFFFFFFu;
    bool     clut_loaded = false;
    bool     in_flush_draws = false;
    bool     pending_has_indexed = false;
    bool     last_clut_is8 = false;
    uint32_t last_clut_cbp = 0xFFFFFFFFu;
    GsPsm    last_clut_cpsm = GsPsm::PSMCT32;
    uint32_t last_clut_csm = 0;
    uint32_t last_clut_csa = 0;
    uint64_t last_clut_pgen0 = 0;
    uint64_t last_clut_pgen1 = 0;
    uint64_t last_clut_self_gen = 0;

    // 24-bit PSMCT24 / PSMZ24 HWREG streaming carry buffer
    uint8_t  carry24[3] = {};
    uint32_t carry24_len = 0;

    // LOCAL->HOST read cursor
    uint32_t lh_x = 0;
    uint32_t lh_y = 0;

    // Zero-malloc reusable 16-slot texture-cache snapshot pool (retains heap buffers across TEXFLUSH!)
    static constexpr uint32_t kMaxSnapSlots = 16u;
    SnapSlot       snap_pool[kMaxSnapSlots];
    uint32_t       snap_count = 0;
    uint32_t       snap_next_evict = 0;
    TexSnapKey     last_snap_key{};
    const uint8_t* last_snap_ptr = nullptr;
    uint64_t       last_snap_hash = 0;

    // 256-slot ClutSnap ring eliminating premature Gs::load_clut -> flush_draws() storms!
    static constexpr uint32_t kMaxClutSnaps = 256u;
    alignas(64) uint32_t clut_snaps[kMaxClutSnaps][256] = {};
    uint64_t             clut_snap_gens[kMaxClutSnaps] = {};
    uint32_t             clut_snap_count = 0;
    uint16_t             cur_clut_snap_id = 0xFFFFu;
    uint64_t             cur_clut_snap_gen = 0;

    // 4,096-slot direct-mapped 8x8 VQ block memoization (invalidated by vq_ext_gen on external VRAM writes!)
    static constexpr uint32_t kVqMemoSize = 4096u;
    VqMemoEntry vq_memo[kVqMemoSize];
    uint32_t    vq_ext_gen[GS_NUM_PAGES] = {};
    uint64_t    cached_vq_clut_gen = 0;
    uint64_t    cached_vq_clut_hash = 0;

    // Batched dirty-page mask for 10,240/frame VQ fast-path
    uint64_t vq_dirty_mask[8] = {};
    bool     vq_dirty_any = false;

    // Cached VQ-eligibility & unpacked register fields (recomputed only when state_dirty_gen_ changes!)
    uint32_t vq_cache_gen = 0;
    uint32_t vq_snap_gen = 0;
    bool     vq_eligible = false;
    uint32_t vq_fbp = 0;
    uint32_t vq_tbp = 0;
    uint32_t vq_tbw = 0;
    uint32_t vq_tw = 0;
    uint32_t vq_th = 0;
    uint32_t vq_csa = 0;
    GsPsm    vq_tpsm = GsPsm::PSMCT32;
    GsPsm    vq_cpsm = GsPsm::PSMCT32;
    int32_t  vq_scx0 = 0, vq_scx1 = 0, vq_scy0 = 0, vq_scy1 = 0;

    void clear_snaps() noexcept {
        for (uint32_t i = 0; i < snap_count; ++i) snap_pool[i].valid = false;
        snap_count = 0;
        snap_next_evict = 0;
        last_snap_ptr = nullptr;
        last_snap_hash = 0;
        vq_snap_gen = 0;
    }

    void reset() noexcept {
        cbp0 = 0xFFFFFFFFu;
        cbp1 = 0xFFFFFFFFu;
        clut_loaded = false;
        in_flush_draws = false;
        pending_has_indexed = false;
        last_clut_is8 = false;
        last_clut_cbp = 0xFFFFFFFFu;
        last_clut_cpsm = GsPsm::PSMCT32;
        last_clut_csm = 0;
        last_clut_csa = 0;
        last_clut_pgen0 = 0;
        last_clut_pgen1 = 0;
        last_clut_self_gen = 0;
        carry24_len = 0;
        lh_x = 0;
        lh_y = 0;
        clut_snap_count = 0;
        cur_clut_snap_id = 0xFFFFu;
        cur_clut_snap_gen = 0;
        for (uint32_t i = 0; i < kVqMemoSize; ++i) vq_memo[i].dst_key = 0xFFFFFFFFu;
        std::memset(vq_ext_gen, 0, sizeof(vq_ext_gen));
        cached_vq_clut_gen = 0;
        cached_vq_clut_hash = 0;
        std::memset(vq_dirty_mask, 0, sizeof(vq_dirty_mask));
        vq_dirty_any = false;
        vq_cache_gen = 0;
        vq_eligible = false;
        clear_snaps();
    }
};

// ============================================================================
// Gs Construction / Destruction / Reset
// ============================================================================

Gs::Gs(Machine* m) : machine_(m), extras_(std::make_unique<GsExtras>()) {
    (void)machine_;
    vram_ = new (std::align_val_t{64}) uint8_t[GS_VRAM_SIZE];
    reset();
}

Gs::~Gs() {
    extras_.reset();
    if (vram_) {
        operator delete[](vram_, std::align_val_t{64});
        vram_ = nullptr;
    }
}

void Gs::reset() {
    if (vram_) std::memset(vram_, 0, GS_VRAM_SIZE);
    std::memset(clut_, 0, sizeof(clut_));
    for (uint32_t i = 0; i < GS_NUM_PAGES; ++i) page_gen_[i] = 1;
    vram_gen_ = 1;
    clut_gen_ = 1;
    texflush_epoch_ = 1;

    ctx_[0] = {};
    ctx_[1] = {};
    prim_ = 0;
    prmode_ = 0;
    prmodecont_ = 1;
    eff_prim_ = 0;
    texclut_ = 0;
    scanmsk_ = 0;
    texa_ = 0;
    fogcol_ = 0;
    dimx_ = 0;
    dthe_ = 0;
    colclamp_ = 1;
    pabe_ = 0;

    cur_r_ = cur_g_ = cur_b_ = 0;
    cur_a_ = 0x80;
    cur_fog_ = 0;
    cur_s_ = cur_t_ = 0.0f;
    cur_q_ = 1.0f;
    cur_u_ = cur_v_ = 0;
    vqueue_len_ = 0;

    pending_calls_.clear();
    pending_verts_.clear();
    pending_calls_.reserve(256);
    pending_verts_.reserve(4096);
    state_dirty_gen_ = 1;
    last_call_gen_   = 0;
    last_norm_type_  = 0xFF;

    bitbltbuf_ = trxpos_ = trxreg_ = 0;
    trxdir_ = 3;
    trx_x_ = trx_y_ = trx_w_ = trx_h_ = 0;
    trx_dbp_ = trx_dbw_ = trx_dsax_ = trx_dsay_ = 0;
    trx_sbp_ = trx_sbw_ = trx_ssax_ = trx_ssay_ = 0;
    trx_dpsm_ = trx_spsm_ = GsPsm::PSMCT32;

    pmode_ = smode1_ = smode2_ = srfsh_ = 0;
    synch1_ = synch2_ = syncv_ = 0;
    dispfb1_ = display1_ = dispfb2_ = display2_ = 0;
    extbuf_ = extdata_ = extwrite_ = bgcolor_ = 0;
    csr_ = 0;
    imr_ = 0xFF00u;
    busdir_ = 0;
    siglblid_ = 0;

    odd_field_ = false;
    frame_index_ = 0;
    draw_count_ = 0;
    transfer_count_ = 0;

    extras_->reset();
}

// ============================================================================
// Exact PS2 Swizzle Functions
// ============================================================================

uint32_t Gs::swizzle_addr_ct32(uint32_t bp, uint32_t bw, uint32_t x, uint32_t y) noexcept {
    const uint32_t pr = pages_per_row(bw, 64u);
    const uint32_t page = (x >> 6) + (y >> 5) * pr;
    return (bp * 256u + page * GS_PAGE_SIZE + swizzle_lut().ct32[y & 31u][x & 63u]) & GS_VRAM_MASK;
}

uint32_t Gs::swizzle_addr_ct16(uint32_t bp, uint32_t bw, uint32_t x, uint32_t y) noexcept {
    const uint32_t pr = pages_per_row(bw, 64u);
    const uint32_t page = (x >> 6) + (y >> 6) * pr;
    return (bp * 256u + page * GS_PAGE_SIZE + swizzle_lut().ct16[y & 63u][x & 63u]) & GS_VRAM_MASK;
}

uint32_t Gs::swizzle_addr_ct16s(uint32_t bp, uint32_t bw, uint32_t x, uint32_t y) noexcept {
    const uint32_t pr = pages_per_row(bw, 64u);
    const uint32_t page = (x >> 6) + (y >> 6) * pr;
    return (bp * 256u + page * GS_PAGE_SIZE + swizzle_lut().ct16s[y & 63u][x & 63u]) & GS_VRAM_MASK;
}

uint32_t Gs::swizzle_addr_t8(uint32_t bp, uint32_t bw, uint32_t x, uint32_t y) noexcept {
    const uint32_t pr = pages_per_row(bw, 128u);
    const uint32_t page = (x >> 7) + (y >> 6) * pr;
    return (bp * 256u + page * GS_PAGE_SIZE + swizzle_lut().t8[y & 63u][x & 127u]) & GS_VRAM_MASK;
}

uint32_t Gs::swizzle_addr_t4(uint32_t bp, uint32_t bw, uint32_t x, uint32_t y, uint32_t& nibble_shift) noexcept {
    const uint32_t pr = pages_per_row(bw, 128u);
    const uint32_t page = (x >> 7) + (y >> 7) * pr;
    const uint32_t nib = swizzle_lut().t4_nibble[y & 127u][x & 127u];
    nibble_shift = (nib & 1u) << 2;
    return (bp * 256u + page * GS_PAGE_SIZE + (nib >> 1)) & GS_VRAM_MASK;
}

uint32_t Gs::swizzle_addr_z32(uint32_t bp, uint32_t bw, uint32_t x, uint32_t y) noexcept {
    const uint32_t pr = pages_per_row(bw, 64u);
    const uint32_t page = (x >> 6) + (y >> 5) * pr;
    return (bp * 256u + page * GS_PAGE_SIZE + swizzle_lut().z32[y & 31u][x & 63u]) & GS_VRAM_MASK;
}

uint32_t Gs::swizzle_addr_z16(uint32_t bp, uint32_t bw, uint32_t x, uint32_t y) noexcept {
    const uint32_t pr = pages_per_row(bw, 64u);
    const uint32_t page = (x >> 6) + (y >> 6) * pr;
    return (bp * 256u + page * GS_PAGE_SIZE + swizzle_lut().z16[y & 63u][x & 63u]) & GS_VRAM_MASK;
}

uint32_t Gs::swizzle_addr_z16s(uint32_t bp, uint32_t bw, uint32_t x, uint32_t y) noexcept {
    const uint32_t pr = pages_per_row(bw, 64u);
    const uint32_t page = (x >> 6) + (y >> 6) * pr;
    return (bp * 256u + page * GS_PAGE_SIZE + swizzle_lut().z16s[y & 63u][x & 63u]) & GS_VRAM_MASK;
}

// ============================================================================
// Pixel / Texel VRAM Read & Write Helpers
// ============================================================================

void Gs::mark_page_dirty(uint32_t byte_addr) noexcept {
    const uint32_t page = (byte_addr & GS_VRAM_MASK) >> 13;
    ++page_gen_[page];
    ++vram_gen_;
    ++extras_->vq_ext_gen[page];
}

const uint32_t* Gs::clut_snap_data(uint16_t snap_id) const noexcept {
    if (snap_id < extras_->clut_snap_count) {
        return extras_->clut_snaps[snap_id];
    }
    return clut_;
}

uint64_t Gs::clut_snap_gen(uint16_t snap_id) const noexcept {
    if (snap_id < extras_->clut_snap_count) {
        return extras_->clut_snap_gens[snap_id];
    }
    return clut_gen_;
}

uint32_t Gs::read_pixel32(uint32_t bp, uint32_t bw, GsPsm psm, uint32_t x, uint32_t y) const noexcept {
    switch (psm) {
        case GsPsm::PSMCT32: {
            uint32_t v;
            std::memcpy(&v, vram_ + swizzle_addr_ct32(bp, bw, x, y), 4);
            return v;
        }
        case GsPsm::PSMCT24: {
            uint32_t v;
            std::memcpy(&v, vram_ + swizzle_addr_ct32(bp, bw, x, y), 4);
            return v & 0x00FFFFFFu;
        }
        case GsPsm::PSMCT16: {
            uint16_t v;
            std::memcpy(&v, vram_ + swizzle_addr_ct16(bp, bw, x, y), 2);
            return v;
        }
        case GsPsm::PSMCT16S: {
            uint16_t v;
            std::memcpy(&v, vram_ + swizzle_addr_ct16s(bp, bw, x, y), 2);
            return v;
        }
        case GsPsm::PSMZ32: {
            uint32_t v;
            std::memcpy(&v, vram_ + swizzle_addr_z32(bp, bw, x, y), 4);
            return v;
        }
        case GsPsm::PSMZ24: {
            uint32_t v;
            std::memcpy(&v, vram_ + swizzle_addr_z32(bp, bw, x, y), 4);
            return v & 0x00FFFFFFu;
        }
        case GsPsm::PSMZ16: {
            uint16_t v;
            std::memcpy(&v, vram_ + swizzle_addr_z16(bp, bw, x, y), 2);
            return v;
        }
        case GsPsm::PSMZ16S: {
            uint16_t v;
            std::memcpy(&v, vram_ + swizzle_addr_z16s(bp, bw, x, y), 2);
            return v;
        }
        case GsPsm::PSMT8:
        case GsPsm::PSMT4:
        case GsPsm::PSMT8H:
        case GsPsm::PSMT4HL:
        case GsPsm::PSMT4HH:
            return read_texel8(bp, bw, psm, x, y);
        default: {
            uint32_t v;
            std::memcpy(&v, vram_ + swizzle_addr_ct32(bp, bw, x, y), 4);
            return v;
        }
    }
}

void Gs::write_pixel32(uint32_t bp, uint32_t bw, GsPsm psm, uint32_t x, uint32_t y, uint32_t rgba) noexcept {
    switch (psm) {
        case GsPsm::PSMCT32: {
            const uint32_t a = swizzle_addr_ct32(bp, bw, x, y);
            std::memcpy(vram_ + a, &rgba, 4);
            mark_page_dirty(a);
            break;
        }
        case GsPsm::PSMCT24: {
            const uint32_t a = swizzle_addr_ct32(bp, bw, x, y);
            uint32_t cur;
            std::memcpy(&cur, vram_ + a, 4);
            cur = (cur & 0xFF000000u) | (rgba & 0x00FFFFFFu);
            std::memcpy(vram_ + a, &cur, 4);
            mark_page_dirty(a);
            break;
        }
        case GsPsm::PSMCT16: {
            const uint32_t a = swizzle_addr_ct16(bp, bw, x, y);
            const uint16_t v = static_cast<uint16_t>(rgba & 0xFFFFu);
            std::memcpy(vram_ + a, &v, 2);
            mark_page_dirty(a);
            break;
        }
        case GsPsm::PSMCT16S: {
            const uint32_t a = swizzle_addr_ct16s(bp, bw, x, y);
            const uint16_t v = static_cast<uint16_t>(rgba & 0xFFFFu);
            std::memcpy(vram_ + a, &v, 2);
            mark_page_dirty(a);
            break;
        }
        case GsPsm::PSMZ32: {
            const uint32_t a = swizzle_addr_z32(bp, bw, x, y);
            std::memcpy(vram_ + a, &rgba, 4);
            mark_page_dirty(a);
            break;
        }
        case GsPsm::PSMZ24: {
            const uint32_t a = swizzle_addr_z32(bp, bw, x, y);
            uint32_t cur;
            std::memcpy(&cur, vram_ + a, 4);
            cur = (cur & 0xFF000000u) | (rgba & 0x00FFFFFFu);
            std::memcpy(vram_ + a, &cur, 4);
            mark_page_dirty(a);
            break;
        }
        case GsPsm::PSMZ16: {
            const uint32_t a = swizzle_addr_z16(bp, bw, x, y);
            const uint16_t v = static_cast<uint16_t>(rgba & 0xFFFFu);
            std::memcpy(vram_ + a, &v, 2);
            mark_page_dirty(a);
            break;
        }
        case GsPsm::PSMZ16S: {
            const uint32_t a = swizzle_addr_z16s(bp, bw, x, y);
            const uint16_t v = static_cast<uint16_t>(rgba & 0xFFFFu);
            std::memcpy(vram_ + a, &v, 2);
            mark_page_dirty(a);
            break;
        }
        case GsPsm::PSMT8:
        case GsPsm::PSMT4:
        case GsPsm::PSMT8H:
        case GsPsm::PSMT4HL:
        case GsPsm::PSMT4HH:
            write_texel8(bp, bw, psm, x, y, static_cast<uint8_t>(rgba & 0xFFu));
            break;
        default: {
            const uint32_t a = swizzle_addr_ct32(bp, bw, x, y);
            std::memcpy(vram_ + a, &rgba, 4);
            mark_page_dirty(a);
            break;
        }
    }
}

uint8_t Gs::read_texel8(uint32_t bp, uint32_t bw, GsPsm psm, uint32_t x, uint32_t y) const noexcept {
    switch (psm) {
        case GsPsm::PSMT8:
            return vram_[swizzle_addr_t8(bp, bw, x, y)];
        case GsPsm::PSMT4: {
            uint32_t shift = 0;
            const uint32_t a = swizzle_addr_t4(bp, bw, x, y, shift);
            return static_cast<uint8_t>((vram_[a] >> shift) & 0x0Fu);
        }
        case GsPsm::PSMT8H: {
            const uint32_t a = swizzle_addr_ct32(bp, bw, x, y);
            return vram_[a + 3u];
        }
        case GsPsm::PSMT4HL: {
            const uint32_t a = swizzle_addr_ct32(bp, bw, x, y);
            return static_cast<uint8_t>(vram_[a + 3u] & 0x0Fu);
        }
        case GsPsm::PSMT4HH: {
            const uint32_t a = swizzle_addr_ct32(bp, bw, x, y);
            return static_cast<uint8_t>((vram_[a + 3u] >> 4) & 0x0Fu);
        }
        default:
            return 0;
    }
}

void Gs::write_texel8(uint32_t bp, uint32_t bw, GsPsm psm, uint32_t x, uint32_t y, uint8_t idx) noexcept {
    switch (psm) {
        case GsPsm::PSMT8: {
            const uint32_t a = swizzle_addr_t8(bp, bw, x, y);
            vram_[a] = idx;
            mark_page_dirty(a);
            break;
        }
        case GsPsm::PSMT4: {
            uint32_t shift = 0;
            const uint32_t a = swizzle_addr_t4(bp, bw, x, y, shift);
            const uint8_t mask = static_cast<uint8_t>(0x0Fu << shift);
            vram_[a] = static_cast<uint8_t>((vram_[a] & ~mask) | ((idx & 0x0Fu) << shift));
            mark_page_dirty(a);
            break;
        }
        case GsPsm::PSMT8H: {
            const uint32_t a = swizzle_addr_ct32(bp, bw, x, y);
            vram_[a + 3u] = idx;
            mark_page_dirty(a);
            break;
        }
        case GsPsm::PSMT4HL: {
            const uint32_t a = swizzle_addr_ct32(bp, bw, x, y);
            vram_[a + 3u] = static_cast<uint8_t>((vram_[a + 3u] & 0xF0u) | (idx & 0x0Fu));
            mark_page_dirty(a);
            break;
        }
        case GsPsm::PSMT4HH: {
            const uint32_t a = swizzle_addr_ct32(bp, bw, x, y);
            vram_[a + 3u] = static_cast<uint8_t>((vram_[a + 3u] & 0x0Fu) | ((idx & 0x0Fu) << 4));
            mark_page_dirty(a);
            break;
        }
        default:
            break;
    }
}

// ============================================================================
// CLUT Loading (CSM1 & CSM2, CT32/CT24/CT16/CT16S, CLD 0..5)
// ============================================================================

void Gs::load_clut(uint64_t tex0) {
    const uint32_t cld = static_cast<uint32_t>((tex0 >> 61) & 7u);
    const uint32_t cbp = static_cast<uint32_t>((tex0 >> 37) & 0x3FFFu);
    GsExtras& ex = *extras_;

    bool do_load = false;
    switch (cld) {
        case 0: do_load = false; break;
        case 1: do_load = true; break;
        case 2: do_load = true; ex.cbp0 = cbp; break;
        case 3: do_load = true; ex.cbp1 = cbp; break;
        case 4:
            if (ex.cbp0 != cbp) do_load = true;
            ex.cbp0 = cbp;
            break;
        case 5:
            if (ex.cbp1 != cbp) do_load = true;
            ex.cbp1 = cbp;
            break;
        default:
            do_load = false;
            break;
    }
    if (!do_load) return;

    const GsPsm psm = static_cast<GsPsm>((tex0 >> 20) & 0x3Fu);
    const uint32_t cpsm_raw = static_cast<uint32_t>((tex0 >> 51) & 0xFu);
    const GsPsm cpsm = (cpsm_raw == 0u) ? GsPsm::PSMCT32 : static_cast<GsPsm>(cpsm_raw);
    const uint32_t csm = static_cast<uint32_t>((tex0 >> 55) & 1u);
    const uint32_t csa = static_cast<uint32_t>((tex0 >> 56) & 0x1Fu);

    const bool is_8bit = (psm == GsPsm::PSMT8 || psm == GsPsm::PSMT8H);
    const bool is_4bit = (psm == GsPsm::PSMT4 || psm == GsPsm::PSMT4HL || psm == GsPsm::PSMT4HH);
    if (!is_8bit && !is_4bit) return;

    const uint32_t entries = is_8bit ? 256u : 16u;
    const bool is_16bit_clut = (cpsm == GsPsm::PSMCT16 || cpsm == GsPsm::PSMCT16S);
    auto* clut16 = reinterpret_cast<uint16_t*>(clut_);

    const SwizzleTables& lut = swizzle_lut();
    const uint32_t base = cbp * 256u;
    const uint32_t cp0 = (base & GS_VRAM_MASK) >> 13;
    const uint32_t cp1 = ((base + GS_PAGE_SIZE - 1u) & GS_VRAM_MASK) >> 13;

    // O(1) page-gen shortcut for CSM1 reloads of the exact same unmodified CLUT pages:
    // skips swizzle gather, memcmp, and flush_draws() completely!
    if (csm == 0u && ex.clut_loaded &&
        ex.last_clut_cbp == cbp && ex.last_clut_cpsm == cpsm &&
        ex.last_clut_csm == 0u && ex.last_clut_csa == csa &&
        ex.last_clut_is8 == is_8bit && ex.last_clut_self_gen == clut_gen_ &&
        page_gen_[cp0] == ex.last_clut_pgen0 && page_gen_[cp1] == ex.last_clut_pgen1) {
        return;
    }

    // Decode incoming VRAM CLUT into a stack buffer FIRST and pre-compare against clut_[]
    // so redundant CLD=1/2/3 reloads of an unchanged palette NEVER trigger mid-frame flush_draws()!
    if (is_16bit_clut) {
        uint16_t tmp16[256];
        const uint32_t dst_off = (csm == 1u)
            ? ((csa * 16u) & 511u)
            : (is_8bit ? ((csa & 16u) ? 256u : 0u) : ((csa * 16u) & 511u));
        if (csm == 1u) {
            const uint32_t cbw = static_cast<uint32_t>(texclut_ & 0x3Fu);
            const uint32_t cou = static_cast<uint32_t>((texclut_ >> 6) & 0x3Fu) * 16u;
            const uint32_t cov = static_cast<uint32_t>((texclut_ >> 12) & 0x3FFu);
            const auto& tbl = (cpsm == GsPsm::PSMCT16S) ? lut.ct16s : lut.ct16;
            const uint32_t pr = pages_per_row(cbw, 64u);
            const uint32_t py_off = (cov >> 6) * pr;
            const uint16_t* rlut = tbl[cov & 63u];
            for (uint32_t i = 0; i < entries; ++i) {
                const uint32_t cx = (cou + i) & 0x7FFu;
                const uint32_t addr = (base + ((cx >> 6) + py_off) * GS_PAGE_SIZE + rlut[cx & 63u]) & GS_VRAM_MASK;
                std::memcpy(&tmp16[i], vram_ + addr, 2);
            }
        } else {
            const bool in_bounds = (base + GS_PAGE_SIZE <= GS_VRAM_SIZE);
            const uint8_t* vp = vram_ + base;
            const uint16_t* offs = is_8bit
                ? ((cpsm == GsPsm::PSMCT16S) ? lut.clut8_ct16s : lut.clut8_ct16)
                : ((cpsm == GsPsm::PSMCT16S) ? lut.clut4_ct16s : lut.clut4_ct16);
            if (in_bounds) {
                for (uint32_t i = 0; i < entries; ++i) std::memcpy(&tmp16[i], vp + offs[i], 2);
            } else {
                for (uint32_t i = 0; i < entries; ++i) std::memcpy(&tmp16[i], vram_ + ((base + offs[i]) & GS_VRAM_MASK), 2);
            }
        }
        bool changed = false;
        if (dst_off + entries <= 512u) {
            changed = (std::memcmp(&clut16[dst_off], tmp16, entries * 2u) != 0);
        } else {
            for (uint32_t i = 0; i < entries; ++i) {
                if (clut16[(dst_off + i) & 511u] != tmp16[i]) { changed = true; break; }
            }
        }
        if (changed) {
            if (dst_off + entries <= 512u) {
                std::memcpy(&clut16[dst_off], tmp16, entries * 2u);
            } else {
                for (uint32_t i = 0; i < entries; ++i) clut16[(dst_off + i) & 511u] = tmp16[i];
            }
            ++clut_gen_;
            ++state_dirty_gen_;
        }
    } else {
        const uint32_t dst_off = (csm == 1u)
            ? ((csa & 15u) * 16u)
            : (is_8bit ? 0u : ((csa & 15u) * 16u));
        const bool in_bounds = (base + GS_PAGE_SIZE <= GS_VRAM_SIZE);
        // Ultra-fast 1-pass 64-bit paired CSM1 8-bit CLUT load:
        //   0 stack buffer, 0 memcmp, 0 second memcpy, 0 flush_draws()!
        //   (Pending indexed draws already hold immutable palettes in extras_->clut_snaps[]!)
        if (csm == 0u && in_bounds && is_8bit) {
            const uint8_t* vp = vram_ + base;
            const uint16_t* offs = lut.clut8_ct32;
            uint64_t diff64 = 0;
            for (uint32_t i = 0; i < 256u; i += 8u) {
                uint64_t n0, n1, n2, n3, o0, o1, o2, o3;
                std::memcpy(&n0, vp + offs[i + 0], 8);
                std::memcpy(&n1, vp + offs[i + 2], 8);
                std::memcpy(&n2, vp + offs[i + 4], 8);
                std::memcpy(&n3, vp + offs[i + 6], 8);
                std::memcpy(&o0, &clut_[i + 0], 8);
                std::memcpy(&o1, &clut_[i + 2], 8);
                std::memcpy(&o2, &clut_[i + 4], 8);
                std::memcpy(&o3, &clut_[i + 6], 8);
                diff64 |= (o0 ^ n0) | (o1 ^ n1) | (o2 ^ n2) | (o3 ^ n3);
                std::memcpy(&clut_[i + 0], &n0, 8);
                std::memcpy(&clut_[i + 2], &n1, 8);
                std::memcpy(&clut_[i + 4], &n2, 8);
                std::memcpy(&clut_[i + 6], &n3, 8);
            }
            if (diff64 != 0ULL) {
                ++clut_gen_;
                ++state_dirty_gen_;
            }
        } else {
            uint32_t tmp32[256];
            if (csm == 1u) {
                const uint32_t cbw = static_cast<uint32_t>(texclut_ & 0x3Fu);
                const uint32_t cou = static_cast<uint32_t>((texclut_ >> 6) & 0x3Fu) * 16u;
                const uint32_t cov = static_cast<uint32_t>((texclut_ >> 12) & 0x3FFu);
                const uint32_t pr = pages_per_row(cbw, 64u);
                const uint32_t py_off = (cov >> 5) * pr;
                const uint16_t* rlut = lut.ct32[cov & 31u];
                for (uint32_t i = 0; i < entries; ++i) {
                    const uint32_t cx = (cou + i) & 0x7FFu;
                    const uint32_t addr = (base + ((cx >> 6) + py_off) * GS_PAGE_SIZE + rlut[cx & 63u]) & GS_VRAM_MASK;
                    std::memcpy(&tmp32[i], vram_ + addr, 4);
                }
            } else {
                const uint8_t* vp = vram_ + base;
                const uint16_t* offs = is_8bit ? lut.clut8_ct32 : lut.clut4_ct32;
                if (in_bounds && is_8bit) {
                    for (uint32_t i = 0; i < 256u; i += 8u) {
                        std::memcpy(&tmp32[i + 0], vp + offs[i + 0], 8);
                        std::memcpy(&tmp32[i + 2], vp + offs[i + 2], 8);
                        std::memcpy(&tmp32[i + 4], vp + offs[i + 4], 8);
                        std::memcpy(&tmp32[i + 6], vp + offs[i + 6], 8);
                    }
                } else if (in_bounds) {
                    for (uint32_t i = 0; i < entries; ++i) std::memcpy(&tmp32[i], vp + offs[i], 4);
                } else {
                    for (uint32_t i = 0; i < entries; ++i) std::memcpy(&tmp32[i], vram_ + ((base + offs[i]) & GS_VRAM_MASK), 4);
                }
            }
            bool changed = false;
            if (dst_off + entries <= 256u) {
                changed = (std::memcmp(&clut_[dst_off], tmp32, entries * 4u) != 0);
            } else {
                for (uint32_t i = 0; i < entries; ++i) {
                    if (clut_[(dst_off + i) & 255u] != tmp32[i]) { changed = true; break; }
                }
            }
            if (changed) {
                if (dst_off + entries <= 256u) {
                    std::memcpy(&clut_[dst_off], tmp32, entries * 4u);
                } else {
                    for (uint32_t i = 0; i < entries; ++i) clut_[(dst_off + i) & 255u] = tmp32[i];
                }
                ++clut_gen_;
                ++state_dirty_gen_;
            }
        }
    }

    ex.clut_loaded = true;
    ex.last_clut_is8 = is_8bit;
    ex.last_clut_cbp = cbp;
    ex.last_clut_cpsm = cpsm;
    ex.last_clut_csm = csm;
    ex.last_clut_csa = csa;
    ex.last_clut_pgen0 = page_gen_[cp0];
    ex.last_clut_pgen1 = page_gen_[cp1];
    ex.last_clut_self_gen = clut_gen_;
}

// ============================================================================
// Texture & Framebuffer Decoding into Linear RGBA8
// ============================================================================

void Gs::decode_texture_rgba8(uint32_t tbp, uint32_t tbw, GsPsm psm,
                              uint32_t width, uint32_t height,
                              uint32_t cbp, GsPsm cpsm, uint32_t csm, uint32_t csa,
                              uint64_t texa, uint32_t* out_rgba) const {
    decode_texture_rgba8_clut(tbp, tbw, psm, width, height, cbp, cpsm, csm, csa, texa, out_rgba, nullptr);
}

void Gs::decode_texture_rgba8_clut(uint32_t tbp, uint32_t tbw, GsPsm psm,
                                   uint32_t width, uint32_t height,
                                   uint32_t cbp, GsPsm cpsm, uint32_t csm, uint32_t csa,
                                   uint64_t texa, uint32_t* out_rgba,
                                   const uint32_t* explicit_clut) const {
    if (!out_rgba || width == 0 || height == 0) return;

    const bool is_8bit = (psm == GsPsm::PSMT8 || psm == GsPsm::PSMT8H);
    const bool is_4bit = (psm == GsPsm::PSMT4 || psm == GsPsm::PSMT4HL || psm == GsPsm::PSMT4HH);

    if (is_8bit || is_4bit) {
        const GsPsm eff_cpsm = (static_cast<uint8_t>(cpsm) == 0u) ? GsPsm::PSMCT32 : cpsm;
        const bool is_16bit_clut = (eff_cpsm == GsPsm::PSMCT16 || eff_cpsm == GsPsm::PSMCT16S);
        const bool is_24bit_clut = (eff_cpsm == GsPsm::PSMCT24);

        // Build resolved 256-entry RGBA8 lookup table.
        // If explicit_clut (from ClutSnap) is provided, use it directly; else use active clut_[] or VRAM.
        uint32_t pal[256];
        const GsExtras& ex = *extras_;
        const bool use_cache = (explicit_clut != nullptr) ||
                               (ex.clut_loaded && (ex.in_flush_draws ||
                                (ex.last_clut_cbp == cbp && ex.last_clut_cpsm == eff_cpsm && ex.last_clut_csm == csm)));
        const uint32_t* src_clut32 = explicit_clut ? explicit_clut : clut_;
        const auto* clut16 = reinterpret_cast<const uint16_t*>(src_clut32);
        const uint32_t n = is_8bit ? 256u : 16u;
        const SwizzleTables& clut_lut = swizzle_lut();

        if (use_cache) {
            if (is_16bit_clut) {
                const uint32_t base_slot = is_8bit ? ((csa & 16u) ? 256u : 0u) : ((csa * 16u) & 511u);
                for (uint32_t i = 0; i < n; ++i) {
                    pal[i] = expand_rgba16(clut16[(base_slot + i) & 511u], texa);
                }
            } else if (is_24bit_clut) {
                const uint32_t base_slot = is_8bit ? 0u : ((csa & 15u) * 16u);
                for (uint32_t i = 0; i < n; ++i) {
                    pal[i] = expand_rgba24(src_clut32[(base_slot + i) & 255u], texa);
                }
            } else {
                const uint32_t base_slot = is_8bit ? 0u : ((csa & 15u) * 16u);
                if (is_8bit) {
                    std::memcpy(pal, src_clut32, 256u * sizeof(uint32_t));
                } else {
                    for (uint32_t i = 0; i < 16u; ++i) pal[i] = src_clut32[(base_slot + i) & 255u];
                }
            }
        } else if (csm == 1u) {
            const uint32_t cbw = static_cast<uint32_t>(texclut_ & 0x3Fu);
            const uint32_t cou = static_cast<uint32_t>((texclut_ >> 6) & 0x3Fu) * 16u;
            const uint32_t cov = static_cast<uint32_t>((texclut_ >> 12) & 0x3FFu);
            const uint32_t cbase = cbp * 256u;
            if (is_16bit_clut) {
                const auto& tbl = (eff_cpsm == GsPsm::PSMCT16S) ? clut_lut.ct16s : clut_lut.ct16;
                const uint32_t pr = pages_per_row(cbw, 64u);
                const uint32_t py_off = (cov >> 6) * pr;
                const uint16_t* rlut = tbl[cov & 63u];
                for (uint32_t i = 0; i < n; ++i) {
                    const uint32_t cx = (cou + i) & 0x7FFu;
                    uint16_t raw16;
                    std::memcpy(&raw16, vram_ + ((cbase + ((cx >> 6) + py_off) * GS_PAGE_SIZE + rlut[cx & 63u]) & GS_VRAM_MASK), 2);
                    pal[i] = expand_rgba16(raw16, texa);
                }
            } else {
                const uint32_t pr = pages_per_row(cbw, 64u);
                const uint32_t py_off = (cov >> 5) * pr;
                const uint16_t* rlut = clut_lut.ct32[cov & 31u];
                for (uint32_t i = 0; i < n; ++i) {
                    const uint32_t cx = (cou + i) & 0x7FFu;
                    uint32_t raw32;
                    std::memcpy(&raw32, vram_ + ((cbase + ((cx >> 6) + py_off) * GS_PAGE_SIZE + rlut[cx & 63u]) & GS_VRAM_MASK), 4);
                    pal[i] = is_24bit_clut ? expand_rgba24(raw32, texa) : raw32;
                }
            }
        } else {
            const uint32_t cbase = cbp * 256u;
            const bool in_bounds = (cbase + GS_PAGE_SIZE <= GS_VRAM_SIZE);
            const uint8_t* vp = vram_ + cbase;
            if (is_16bit_clut) {
                const uint16_t* offs = is_8bit
                    ? ((eff_cpsm == GsPsm::PSMCT16S) ? clut_lut.clut8_ct16s : clut_lut.clut8_ct16)
                    : ((eff_cpsm == GsPsm::PSMCT16S) ? clut_lut.clut4_ct16s : clut_lut.clut4_ct16);
                for (uint32_t i = 0; i < n; ++i) {
                    uint16_t raw16;
                    std::memcpy(&raw16, in_bounds ? (vp + offs[i]) : (vram_ + ((cbase + offs[i]) & GS_VRAM_MASK)), 2);
                    pal[i] = expand_rgba16(raw16, texa);
                }
            } else {
                const uint16_t* offs = is_8bit ? clut_lut.clut8_ct32 : clut_lut.clut4_ct32;
                for (uint32_t i = 0; i < n; ++i) {
                    uint32_t raw32;
                    std::memcpy(&raw32, in_bounds ? (vp + offs[i]) : (vram_ + ((cbase + offs[i]) & GS_VRAM_MASK)), 4);
                    pal[i] = is_24bit_clut ? expand_rgba24(raw32, texa) : raw32;
                }
            }
        }

        if (psm == GsPsm::PSMT8) {
            const SwizzleTables& lut = swizzle_lut();
            const uint32_t pr = pages_per_row(tbw, 128u);
            const uint32_t base = tbp * 256u;
            for (uint32_t y = 0; y < height; ++y) {
                const uint32_t py_off = (y >> 6) * pr;
                const uint16_t* row_lut = lut.t8[y & 63u];
                uint32_t* dst = out_rgba + static_cast<size_t>(y) * width;
                uint32_t x = 0;
                while (x < width) {
                    const uint32_t pg_base = (base + ((x >> 7) + py_off) * GS_PAGE_SIZE) & GS_VRAM_MASK;
                    const uint32_t in_pg = x & 127u;
                    const uint32_t chunk = std::min<uint32_t>(width - x, 128u - in_pg);
                    const uint16_t* lp = row_lut + in_pg;
                    uint32_t* dp = dst + x;
                    if (pg_base + GS_PAGE_SIZE <= GS_VRAM_SIZE) {
                        const uint8_t* vp = vram_ + pg_base;
                        uint32_t k = 0;
                        for (; k + 4u <= chunk; k += 4u) {
                            dp[k + 0] = pal[vp[lp[k + 0]]];
                            dp[k + 1] = pal[vp[lp[k + 1]]];
                            dp[k + 2] = pal[vp[lp[k + 2]]];
                            dp[k + 3] = pal[vp[lp[k + 3]]];
                        }
                        for (; k < chunk; ++k) dp[k] = pal[vp[lp[k]]];
                    } else {
                        for (uint32_t k = 0; k < chunk; ++k) {
                            dp[k] = pal[vram_[(pg_base + lp[k]) & GS_VRAM_MASK]];
                        }
                    }
                    x += chunk;
                }
            }
        } else if (psm == GsPsm::PSMT4) {
            const SwizzleTables& lut = swizzle_lut();
            const uint32_t pr = pages_per_row(tbw, 128u);
            const uint32_t base = tbp * 256u;
            for (uint32_t y = 0; y < height; ++y) {
                const uint32_t py_off = (y >> 7) * pr;
                const uint16_t* row_lut = lut.t4_nibble[y & 127u];
                uint32_t* dst = out_rgba + static_cast<size_t>(y) * width;
                uint32_t x = 0;
                while (x < width) {
                    const uint32_t pg_base = (base + ((x >> 7) + py_off) * GS_PAGE_SIZE) & GS_VRAM_MASK;
                    const uint32_t in_pg = x & 127u;
                    const uint32_t chunk = std::min<uint32_t>(width - x, 128u - in_pg);
                    const uint16_t* lp = row_lut + in_pg;
                    uint32_t* dp = dst + x;
                    if (pg_base + GS_PAGE_SIZE <= GS_VRAM_SIZE) {
                        const uint8_t* vp = vram_ + pg_base;
                        uint32_t k = 0;
                        for (; k + 4u <= chunk; k += 4u) {
                            const uint32_t n0 = lp[k + 0], n1 = lp[k + 1], n2 = lp[k + 2], n3 = lp[k + 3];
                            dp[k + 0] = pal[(vp[n0 >> 1] >> ((n0 & 1u) << 2)) & 0x0Fu];
                            dp[k + 1] = pal[(vp[n1 >> 1] >> ((n1 & 1u) << 2)) & 0x0Fu];
                            dp[k + 2] = pal[(vp[n2 >> 1] >> ((n2 & 1u) << 2)) & 0x0Fu];
                            dp[k + 3] = pal[(vp[n3 >> 1] >> ((n3 & 1u) << 2)) & 0x0Fu];
                        }
                        for (; k < chunk; ++k) {
                            const uint32_t n0 = lp[k];
                            dp[k] = pal[(vp[n0 >> 1] >> ((n0 & 1u) << 2)) & 0x0Fu];
                        }
                    } else {
                        for (uint32_t k = 0; k < chunk; ++k) {
                            const uint32_t nib = lp[k];
                            const uint32_t addr = (pg_base + (nib >> 1)) & GS_VRAM_MASK;
                            dp[k] = pal[(vram_[addr] >> ((nib & 1u) << 2)) & 0x0Fu];
                        }
                    }
                    x += chunk;
                }
            }
        } else {
            for (uint32_t y = 0; y < height; ++y) {
                uint32_t* dst = out_rgba + static_cast<size_t>(y) * width;
                for (uint32_t x = 0; x < width; ++x) {
                    dst[x] = pal[read_texel8(tbp, tbw, psm, x, y)];
                }
            }
        }
        return;
    }

    // Direct color / depth formats
    const SwizzleTables& lut = swizzle_lut();
    const uint32_t base = tbp * 256u;
    if (psm == GsPsm::PSMCT32 || psm == GsPsm::PSMZ32) {
        const auto& tbl = (psm == GsPsm::PSMCT32) ? lut.ct32 : lut.z32;
        const uint32_t pr = pages_per_row(tbw, 64u);
        for (uint32_t y = 0; y < height; ++y) {
            const uint32_t py_off = (y >> 5) * pr;
            const uint16_t* row_lut = tbl[y & 31u];
            uint32_t* dst = out_rgba + static_cast<size_t>(y) * width;
            uint32_t x = 0;
            while (x < width) {
                const uint32_t pg_base = (base + ((x >> 6) + py_off) * GS_PAGE_SIZE) & GS_VRAM_MASK;
                const uint32_t in_pg = x & 63u;
                const uint32_t chunk = std::min<uint32_t>(width - x, 64u - in_pg);
                const uint16_t* lp = row_lut + in_pg;
                uint32_t* dp = dst + x;
                if (pg_base + GS_PAGE_SIZE <= GS_VRAM_SIZE) {
                    const uint8_t* vp = vram_ + pg_base;
                    uint32_t k = 0;
                    if ((in_pg & 1u) != 0u && chunk > 0u) {
                        std::memcpy(&dp[0], vp + lp[0], 4);
                        k = 1u;
                    }
                    // PS2 kCol32 guarantees every even (x, x+1) pair is contiguous 8 bytes!
                    for (; k + 4u <= chunk; k += 4u) {
                        std::memcpy(&dp[k + 0], vp + lp[k + 0], 8);
                        std::memcpy(&dp[k + 2], vp + lp[k + 2], 8);
                    }
                    if (k + 2u <= chunk) {
                        std::memcpy(&dp[k], vp + lp[k], 8);
                        k += 2u;
                    }
                    if (k < chunk) std::memcpy(&dp[k], vp + lp[k], 4);
                } else {
                    for (uint32_t k = 0; k < chunk; ++k) {
                        std::memcpy(&dp[k], vram_ + ((pg_base + lp[k]) & GS_VRAM_MASK), 4);
                    }
                }
                x += chunk;
            }
        }
    } else if (psm == GsPsm::PSMCT24 || psm == GsPsm::PSMZ24) {
        const auto& tbl = (psm == GsPsm::PSMCT24) ? lut.ct32 : lut.z32;
        const uint32_t pr = pages_per_row(tbw, 64u);
        for (uint32_t y = 0; y < height; ++y) {
            const uint32_t py_off = (y >> 5) * pr;
            const uint16_t* row_lut = tbl[y & 31u];
            uint32_t* dst = out_rgba + static_cast<size_t>(y) * width;
            uint32_t x = 0;
            while (x < width) {
                const uint32_t pg_base = (base + ((x >> 6) + py_off) * GS_PAGE_SIZE) & GS_VRAM_MASK;
                const uint32_t in_pg = x & 63u;
                const uint32_t chunk = std::min<uint32_t>(width - x, 64u - in_pg);
                const uint16_t* lp = row_lut + in_pg;
                uint32_t* dp = dst + x;
                if (pg_base + GS_PAGE_SIZE <= GS_VRAM_SIZE) {
                    const uint8_t* vp = vram_ + pg_base;
                    for (uint32_t k = 0; k < chunk; ++k) {
                        uint32_t raw;
                        std::memcpy(&raw, vp + lp[k], 4);
                        dp[k] = expand_rgba24(raw, texa);
                    }
                } else {
                    for (uint32_t k = 0; k < chunk; ++k) {
                        uint32_t raw;
                        std::memcpy(&raw, vram_ + ((pg_base + lp[k]) & GS_VRAM_MASK), 4);
                        dp[k] = expand_rgba24(raw, texa);
                    }
                }
                x += chunk;
            }
        }
    } else {
        // 16-bit CT16 / CT16S / Z16 / Z16S (hoisted LUT page-span decode!)
        const auto& tbl = (psm == GsPsm::PSMCT16)  ? lut.ct16 :
                          (psm == GsPsm::PSMCT16S) ? lut.ct16s :
                          (psm == GsPsm::PSMZ16)   ? lut.z16 : lut.z16s;
        const uint32_t pr = pages_per_row(tbw, 64u);
        for (uint32_t y = 0; y < height; ++y) {
            const uint32_t py_off = (y >> 6) * pr;
            const uint16_t* row_lut = tbl[y & 63u];
            uint32_t* dst = out_rgba + static_cast<size_t>(y) * width;
            uint32_t x = 0;
            while (x < width) {
                const uint32_t pg_base = (base + ((x >> 6) + py_off) * GS_PAGE_SIZE) & GS_VRAM_MASK;
                const uint32_t in_pg = x & 63u;
                const uint32_t chunk = std::min<uint32_t>(width - x, 64u - in_pg);
                const uint16_t* lp = row_lut + in_pg;
                uint32_t* dp = dst + x;
                if (pg_base + GS_PAGE_SIZE <= GS_VRAM_SIZE) {
                    const uint8_t* vp = vram_ + pg_base;
                    for (uint32_t k = 0; k < chunk; ++k) {
                        uint16_t raw;
                        std::memcpy(&raw, vp + lp[k], 2);
                        dp[k] = expand_rgba16(raw, texa);
                    }
                } else {
                    for (uint32_t k = 0; k < chunk; ++k) {
                        uint16_t raw;
                        std::memcpy(&raw, vram_ + ((pg_base + lp[k]) & GS_VRAM_MASK), 2);
                        dp[k] = expand_rgba16(raw, texa);
                    }
                }
                x += chunk;
            }
        }
    }
}

void Gs::decode_framebuffer_rgba8(uint32_t fbp, uint32_t fbw, GsPsm psm,
                                  uint32_t width, uint32_t height,
                                  uint32_t* out_rgba) const {
    // Framebuffer FBP is in 8 KiB page units (32 blocks per page).
    // Display output always shows opaque alpha (0xFF) for 24-bit/16-bit formats.
    const uint64_t opaque_texa = 0x0000008000000080ULL;
    decode_texture_rgba8(fbp * 32u, fbw, psm, width, height, 0, GsPsm::PSMCT32, 0, 0, opaque_texa, out_rgba);
}

// ============================================================================
// Transfers: HOST->LOCAL, LOCAL->LOCAL, LOCAL->HOST
// ============================================================================

void Gs::execute_local_to_local() {
    if (trx_w_ == 0 || trx_h_ == 0) return;
    if (!pending_calls_.empty()) flush_draws();

    const uint32_t dir = static_cast<uint32_t>((trxpos_ >> 59) & 3u);
    // Copy via temporary buffer so overlapping source/destination regions are 100% exact.
    std::vector<uint32_t> tmp(static_cast<size_t>(trx_w_) * trx_h_);
    for (uint32_t j = 0; j < trx_h_; ++j) {
        const uint32_t dy = (dir & 2u) ? (trx_h_ - 1u - j) : j;
        for (uint32_t i = 0; i < trx_w_; ++i) {
            const uint32_t dx = (dir & 1u) ? (trx_w_ - 1u - i) : i;
            tmp[static_cast<size_t>(dy) * trx_w_ + dx] =
                read_pixel32(trx_sbp_, trx_sbw_, trx_spsm_, (trx_ssax_ + dx) & 0x7FFu, (trx_ssay_ + dy) & 0x7FFu);
        }
    }
    for (uint32_t j = 0; j < trx_h_; ++j) {
        for (uint32_t i = 0; i < trx_w_; ++i) {
            write_pixel32(trx_dbp_, trx_dbw_, trx_dpsm_,
                          (trx_dsax_ + i) & 0x7FFu, (trx_dsay_ + j) & 0x7FFu,
                          tmp[static_cast<size_t>(j) * trx_w_ + i]);
        }
    }
    ++transfer_count_;
    extras_->clear_snaps();

    if (renderer_) {
        renderer_->on_local_to_local(trx_sbp_, trx_sbw_, trx_spsm_, trx_ssax_, trx_ssay_,
                                     trx_dbp_, trx_dbw_, trx_dpsm_, trx_dsax_, trx_dsay_,
                                     trx_w_, trx_h_);
    }
}

void Gs::write_hwreg(uint64_t val) {
    write_hwreg_bulk(&val, 1u);
}

void Gs::write_hwreg_bulk(const uint64_t* qwords, size_t qword_count) {
    if (trxdir_ != 0u || !qwords || qword_count == 0 || trx_w_ == 0 || trx_h_ == 0) return;
    if (!pending_calls_.empty()) flush_draws();

    GsExtras& ex = *extras_;
    const SwizzleTables& lut = swizzle_lut();
    // Separate dirty_mask (actual content change -> bumps page_gen_[]!) from touched_mask
    // (all written pages -> notifies GPU RT invalidation even on all-zero HOST->LOCAL clear!).
    uint64_t dirty_mask[8] = {};
    uint64_t touched_mask[8] = {};
    auto mark_span_touched = [&](uint32_t pg_base, bool changed) noexcept {
        const uint32_t p0 = (pg_base & GS_VRAM_MASK) >> 13;
        const uint64_t b0 = 1ULL << (p0 & 63u);
        touched_mask[p0 >> 6] |= b0;
        if (changed) dirty_mask[p0 >> 6] |= b0;
        if ((pg_base & (GS_PAGE_SIZE - 1u)) != 0u) {
            const uint32_t p1 = ((pg_base + GS_PAGE_SIZE - 1u) & GS_VRAM_MASK) >> 13;
            const uint64_t b1 = 1ULL << (p1 & 63u);
            touched_mask[p1 >> 6] |= b1;
            if (changed) dirty_mask[p1 >> 6] |= b1;
        }
    };
    auto mark_addr_touched = [&](uint32_t addr, bool changed) noexcept {
        const uint32_t p0 = (addr & GS_VRAM_MASK) >> 13;
        const uint64_t b0 = 1ULL << (p0 & 63u);
        touched_mask[p0 >> 6] |= b0;
        if (changed) dirty_mask[p0 >> 6] |= b0;
    };

    const uint32_t base = trx_dbp_ * 256u;

    switch (trx_dpsm_) {
        case GsPsm::PSMCT32:
        case GsPsm::PSMZ32: {
            const auto& tbl = (trx_dpsm_ == GsPsm::PSMCT32) ? lut.ct32 : lut.z32;
            const auto& blk_tbl = (trx_dpsm_ == GsPsm::PSMCT32) ? kBlockCT32 : kBlockZ32;
            const uint32_t pr = pages_per_row(trx_dbw_, 64u);
            const auto* src = reinterpret_cast<const uint32_t*>(qwords);
            const size_t total = qword_count * 2u;
            size_t pos = 0;
#if defined(__aarch64__)
            // ARM64 NEON 2-row 64B-column fast path: 8x2 pixels = 1 contiguous GS column (ZERO LUT reads!)
            while (trx_x_ == 0u && trx_y_ + 2u <= trx_h_ && ((trx_dsay_ + trx_y_) & 1u) == 0u &&
                   pos + static_cast<size_t>(trx_w_) * 2u <= total &&
                   (trx_dsax_ & 7u) == 0u && (trx_w_ & 7u) == 0u && trx_w_ > 0u) {
                const uint32_t y0 = (trx_dsay_ + trx_y_) & 0x7FFu;
                const uint32_t py_off = (y0 >> 5) * pr;
                const uint32_t by = (y0 & 31u) >> 3;
                const uint32_t col_off = ((y0 & 7u) >> 1) * 64u;
                const uint32_t* s0 = src + pos;
                const uint32_t* s1 = s0 + trx_w_;
                uint32_t x = trx_dsax_;
                uint32_t i = 0;
                while (i < trx_w_) {
                    const uint32_t gx = x & 0x7FFu;
                    const uint32_t pg_base = (base + ((gx >> 6) + py_off) * GS_PAGE_SIZE) & GS_VRAM_MASK;
                    const uint32_t in_pg = gx & 63u;
                    const uint32_t chunk = std::min<uint32_t>(trx_w_ - i, 64u - in_pg);
                    if (pg_base + GS_PAGE_SIZE <= GS_VRAM_SIZE) {
                        uint8_t* vp = vram_ + pg_base;
                        uint32x4_t diff_v = vdupq_n_u32(0);
                        for (uint32_t k = 0; k < chunk; k += 8u) {
                            const uint32_t bx = (in_pg + k) >> 3;
                            uint32_t* cp = reinterpret_cast<uint32_t*>(vp + static_cast<uint32_t>(blk_tbl[by][bx]) * 256u + col_off);
                            const uint32x4_t r0_lo = vld1q_u32(s0 + i + k);
                            const uint32x4_t r0_hi = vld1q_u32(s0 + i + k + 4u);
                            const uint32x4_t r1_lo = vld1q_u32(s1 + i + k);
                            const uint32x4_t r1_hi = vld1q_u32(s1 + i + k + 4u);
                            const uint32x4_t n0 = vcombine_u32(vget_low_u32(r0_lo),  vget_low_u32(r1_lo));
                            const uint32x4_t n1 = vcombine_u32(vget_high_u32(r0_lo), vget_high_u32(r1_lo));
                            const uint32x4_t n2 = vcombine_u32(vget_low_u32(r0_hi),  vget_low_u32(r1_hi));
                            const uint32x4_t n3 = vcombine_u32(vget_high_u32(r0_hi), vget_high_u32(r1_hi));
                            const uint32x4_t o0 = vld1q_u32(cp + 0);
                            const uint32x4_t o1 = vld1q_u32(cp + 4);
                            const uint32x4_t o2 = vld1q_u32(cp + 8);
                            const uint32x4_t o3 = vld1q_u32(cp + 12);
                            diff_v = vorrq_u32(diff_v, vorrq_u32(vorrq_u32(veorq_u32(o0, n0), veorq_u32(o1, n1)),
                                                                 vorrq_u32(veorq_u32(o2, n2), veorq_u32(o3, n3))));
                            vst1q_u32(cp + 0,  n0);
                            vst1q_u32(cp + 4,  n1);
                            vst1q_u32(cp + 8,  n2);
                            vst1q_u32(cp + 12, n3);
                        }
                        mark_span_touched(pg_base, vmaxvq_u32(diff_v) != 0u);
                    } else {
                        const uint16_t* lp0 = tbl[y0 & 31u] + in_pg;
                        const uint16_t* lp1 = tbl[(y0 + 1u) & 31u] + in_pg;
                        uint32_t diff = 0;
                        for (uint32_t k = 0; k < chunk; ++k) {
                            const uint32_t a0 = (pg_base + lp0[k]) & GS_VRAM_MASK;
                            const uint32_t a1 = (pg_base + lp1[k]) & GS_VRAM_MASK;
                            uint32_t o0, o1;
                            std::memcpy(&o0, vram_ + a0, 4);
                            std::memcpy(&o1, vram_ + a1, 4);
                            diff |= (o0 ^ s0[i + k]) | (o1 ^ s1[i + k]);
                            std::memcpy(vram_ + a0, &s0[i + k], 4);
                            std::memcpy(vram_ + a1, &s1[i + k], 4);
                        }
                        mark_span_touched(pg_base, diff != 0u);
                    }
                    x += chunk;
                    i += chunk;
                }
                pos += static_cast<size_t>(trx_w_) * 2u;
                trx_y_ += 2u;
            }
#endif
            while (pos < total && trx_y_ < trx_h_) {
                const uint32_t y = (trx_dsay_ + trx_y_) & 0x7FFu;
                const uint32_t py_off = (y >> 5) * pr;
                const uint16_t* rlut = tbl[y & 31u];
                const uint32_t run = static_cast<uint32_t>(std::min<size_t>(trx_w_ - trx_x_, total - pos));
                uint32_t x = trx_dsax_ + trx_x_;
                const uint32_t* s = src + pos;
                uint32_t i = 0;
                while (i < run) {
                    const uint32_t gx = x & 0x7FFu;
                    const uint32_t pg_base = (base + ((gx >> 6) + py_off) * GS_PAGE_SIZE) & GS_VRAM_MASK;
                    const uint32_t in_pg = gx & 63u;
                    const uint32_t chunk = std::min<uint32_t>(run - i, 64u - in_pg);
                    const uint16_t* lp = rlut + in_pg;
                    uint64_t diff64 = 0;
                    if (pg_base + GS_PAGE_SIZE <= GS_VRAM_SIZE) {
                        uint8_t* vp = vram_ + pg_base;
                        uint32_t k = 0;
                        // Align to even pixel within page so kCol32 pairs (2m, 2m+1) land at contiguous 8B offsets!
                        if ((in_pg & 1u) != 0u && chunk > 0u) {
                            const uint32_t off = lp[0];
                            const uint32_t nv = s[i];
                            uint32_t ov;
                            std::memcpy(&ov, vp + off, 4);
                            diff64 |= static_cast<uint64_t>(ov ^ nv);
                            std::memcpy(vp + off, &nv, 4);
                            k = 1u;
                        }
                        for (; k + 4u <= chunk; k += 4u) {
                            const uint32_t off0 = lp[k + 0];
                            const uint32_t off1 = lp[k + 2];
                            uint64_t n0, n1, o0, o1;
                            std::memcpy(&n0, &s[i + k + 0], 8);
                            std::memcpy(&n1, &s[i + k + 2], 8);
                            std::memcpy(&o0, vp + off0, 8);
                            std::memcpy(&o1, vp + off1, 8);
                            diff64 |= (o0 ^ n0) | (o1 ^ n1);
                            std::memcpy(vp + off0, &n0, 8);
                            std::memcpy(vp + off1, &n1, 8);
                        }
                        if (k + 2u <= chunk) {
                            const uint32_t off0 = lp[k];
                            uint64_t n0, o0;
                            std::memcpy(&n0, &s[i + k], 8);
                            std::memcpy(&o0, vp + off0, 8);
                            diff64 |= (o0 ^ n0);
                            std::memcpy(vp + off0, &n0, 8);
                            k += 2u;
                        }
                        if (k < chunk) {
                            const uint32_t off = lp[k];
                            const uint32_t nv = s[i + k];
                            uint32_t ov;
                            std::memcpy(&ov, vp + off, 4);
                            diff64 |= static_cast<uint64_t>(ov ^ nv);
                            std::memcpy(vp + off, &nv, 4);
                        }
                    } else {
                        for (uint32_t k = 0; k < chunk; ++k) {
                            const uint32_t a = (pg_base + lp[k]) & GS_VRAM_MASK;
                            uint32_t o;
                            std::memcpy(&o, vram_ + a, 4);
                            diff64 |= static_cast<uint64_t>(o ^ s[i + k]);
                            std::memcpy(vram_ + a, &s[i + k], 4);
                        }
                    }
                    mark_span_touched(pg_base, diff64 != 0ULL);
                    x += chunk;
                    i += chunk;
                }
                pos += run;
                trx_x_ += run;
                if (trx_x_ >= trx_w_) { trx_x_ = 0; ++trx_y_; }
            }
            break;
        }
        case GsPsm::PSMCT24:
        case GsPsm::PSMZ24: {
            const auto& tbl = (trx_dpsm_ == GsPsm::PSMCT24) ? lut.ct32 : lut.z32;
            const uint32_t pr = pages_per_row(trx_dbw_, 64u);
            const auto* bytes = reinterpret_cast<const uint8_t*>(qwords);
            const size_t nbytes = qword_count * 8u;
            for (size_t bi = 0; bi < nbytes && trx_y_ < trx_h_; ++bi) {
                ex.carry24[ex.carry24_len++] = bytes[bi];
                if (ex.carry24_len == 3u) {
                    const uint32_t rgb = static_cast<uint32_t>(ex.carry24[0]) |
                                         (static_cast<uint32_t>(ex.carry24[1]) << 8) |
                                         (static_cast<uint32_t>(ex.carry24[2]) << 16);
                    ex.carry24_len = 0;
                    const uint32_t x = (trx_dsax_ + trx_x_) & 0x7FFu;
                    const uint32_t y = (trx_dsay_ + trx_y_) & 0x7FFu;
                    const uint32_t addr = (base + ((x >> 6) + (y >> 5) * pr) * GS_PAGE_SIZE + tbl[y & 31u][x & 63u]) & GS_VRAM_MASK;
                    uint32_t oldv;
                    std::memcpy(&oldv, vram_ + addr, 4);
                    const uint32_t cur = (oldv & 0xFF000000u) | rgb;
                    std::memcpy(vram_ + addr, &cur, 4);
                    mark_addr_touched(addr, cur != oldv);
                    if (++trx_x_ >= trx_w_) { trx_x_ = 0; ++trx_y_; }
                }
            }
            break;
        }
        case GsPsm::PSMCT16:
        case GsPsm::PSMCT16S:
        case GsPsm::PSMZ16:
        case GsPsm::PSMZ16S: {
            const auto& tbl = (trx_dpsm_ == GsPsm::PSMCT16)  ? lut.ct16 :
                              (trx_dpsm_ == GsPsm::PSMCT16S) ? lut.ct16s :
                              (trx_dpsm_ == GsPsm::PSMZ16)   ? lut.z16 : lut.z16s;
            const auto& blk_tbl = (trx_dpsm_ == GsPsm::PSMCT16)  ? kBlockCT16 :
                                  (trx_dpsm_ == GsPsm::PSMCT16S) ? kBlockCT16S :
                                  (trx_dpsm_ == GsPsm::PSMZ16)   ? kBlockZ16 : kBlockZ16S;
            const uint32_t pr = pages_per_row(trx_dbw_, 64u);
            const auto* src = reinterpret_cast<const uint16_t*>(qwords);
            const size_t total = qword_count * 4u;
            size_t pos = 0;
#if defined(__aarch64__)
            // ARM64 NEON 2-row 64B-column fast path: 16x2 pixels = 1 contiguous GS column (ZERO LUT reads!)
            while (trx_x_ == 0u && trx_y_ + 2u <= trx_h_ && ((trx_dsay_ + trx_y_) & 1u) == 0u &&
                   pos + static_cast<size_t>(trx_w_) * 2u <= total &&
                   (trx_dsax_ & 15u) == 0u && (trx_w_ & 15u) == 0u && trx_w_ > 0u) {
                const uint32_t y0 = (trx_dsay_ + trx_y_) & 0x7FFu;
                const uint32_t py_off = (y0 >> 6) * pr;
                const uint32_t by = (y0 & 63u) >> 3;
                const uint32_t col_off = ((y0 & 7u) >> 1) * 64u;
                const uint16_t* s0 = src + pos;
                const uint16_t* s1 = s0 + trx_w_;
                uint32_t x = trx_dsax_;
                uint32_t i = 0;
                while (i < trx_w_) {
                    const uint32_t gx = x & 0x7FFu;
                    const uint32_t pg_base = (base + ((gx >> 6) + py_off) * GS_PAGE_SIZE) & GS_VRAM_MASK;
                    const uint32_t in_pg = gx & 63u;
                    const uint32_t chunk = std::min<uint32_t>(trx_w_ - i, 64u - in_pg);
                    if (pg_base + GS_PAGE_SIZE <= GS_VRAM_SIZE) {
                        uint8_t* vp = vram_ + pg_base;
                        uint16x8_t diff_v = vdupq_n_u16(0);
                        for (uint32_t k = 0; k < chunk; k += 16u) {
                            const uint32_t bx = (in_pg + k) >> 4;
                            uint16_t* cp = reinterpret_cast<uint16_t*>(vp + static_cast<uint32_t>(blk_tbl[by][bx]) * 256u + col_off);
                            const uint16x8_t r0_lo = vld1q_u16(s0 + i + k);
                            const uint16x8_t r0_hi = vld1q_u16(s0 + i + k + 8u);
                            const uint16x8_t r1_lo = vld1q_u16(s1 + i + k);
                            const uint16x8_t r1_hi = vld1q_u16(s1 + i + k + 8u);
                            const uint16x8_t z0_lo = vzip1q_u16(r0_lo, r0_hi);
                            const uint16x8_t z0_hi = vzip2q_u16(r0_lo, r0_hi);
                            const uint16x8_t z1_lo = vzip1q_u16(r1_lo, r1_hi);
                            const uint16x8_t z1_hi = vzip2q_u16(r1_lo, r1_hi);
                            const uint16x8_t n0 = vcombine_u16(vget_low_u16(z0_lo),  vget_low_u16(z1_lo));
                            const uint16x8_t n1 = vcombine_u16(vget_high_u16(z0_lo), vget_high_u16(z1_lo));
                            const uint16x8_t n2 = vcombine_u16(vget_low_u16(z0_hi),  vget_low_u16(z1_hi));
                            const uint16x8_t n3 = vcombine_u16(vget_high_u16(z0_hi), vget_high_u16(z1_hi));
                            const uint16x8_t o0 = vld1q_u16(cp + 0);
                            const uint16x8_t o1 = vld1q_u16(cp + 8);
                            const uint16x8_t o2 = vld1q_u16(cp + 16);
                            const uint16x8_t o3 = vld1q_u16(cp + 24);
                            diff_v = vorrq_u16(diff_v, vorrq_u16(vorrq_u16(veorq_u16(o0, n0), veorq_u16(o1, n1)),
                                                                 vorrq_u16(veorq_u16(o2, n2), veorq_u16(o3, n3))));
                            vst1q_u16(cp + 0,  n0);
                            vst1q_u16(cp + 8,  n1);
                            vst1q_u16(cp + 16, n2);
                            vst1q_u16(cp + 24, n3);
                        }
                        mark_span_touched(pg_base, vmaxvq_u16(diff_v) != 0u);
                    } else {
                        const uint16_t* lp0 = tbl[y0 & 63u] + in_pg;
                        const uint16_t* lp1 = tbl[(y0 + 1u) & 63u] + in_pg;
                        uint32_t diff = 0;
                        for (uint32_t k = 0; k < chunk; ++k) {
                            const uint32_t a0 = (pg_base + lp0[k]) & GS_VRAM_MASK;
                            const uint32_t a1 = (pg_base + lp1[k]) & GS_VRAM_MASK;
                            uint16_t o0, o1;
                            std::memcpy(&o0, vram_ + a0, 2);
                            std::memcpy(&o1, vram_ + a1, 2);
                            diff |= (o0 ^ s0[i + k]) | (o1 ^ s1[i + k]);
                            std::memcpy(vram_ + a0, &s0[i + k], 2);
                            std::memcpy(vram_ + a1, &s1[i + k], 2);
                        }
                        mark_span_touched(pg_base, diff != 0u);
                    }
                    x += chunk;
                    i += chunk;
                }
                pos += static_cast<size_t>(trx_w_) * 2u;
                trx_y_ += 2u;
            }
#endif
            while (pos < total && trx_y_ < trx_h_) {
                const uint32_t y = (trx_dsay_ + trx_y_) & 0x7FFu;
                const uint32_t py_off = (y >> 6) * pr;
                const uint16_t* rlut = tbl[y & 63u];
                const uint32_t run = static_cast<uint32_t>(std::min<size_t>(trx_w_ - trx_x_, total - pos));
                uint32_t x = trx_dsax_ + trx_x_;
                const uint16_t* s = src + pos;
                uint32_t i = 0;
                while (i < run) {
                    const uint32_t gx = x & 0x7FFu;
                    const uint32_t pg_base = (base + ((gx >> 6) + py_off) * GS_PAGE_SIZE) & GS_VRAM_MASK;
                    const uint32_t in_pg = gx & 63u;
                    const uint32_t chunk = std::min<uint32_t>(run - i, 64u - in_pg);
                    const uint16_t* lp = rlut + in_pg;
                    uint32_t diff = 0;
                    if (pg_base + GS_PAGE_SIZE <= GS_VRAM_SIZE) {
                        uint8_t* vp = vram_ + pg_base;
                        uint32_t k = 0;
                        for (; k + 4u <= chunk; k += 4u) {
                            const uint32_t d0 = lp[k + 0], d1 = lp[k + 1], d2 = lp[k + 2], d3 = lp[k + 3];
                            const uint16_t n0 = s[i + k + 0], n1 = s[i + k + 1];
                            const uint16_t n2 = s[i + k + 2], n3 = s[i + k + 3];
                            uint16_t o0, o1, o2, o3;
                            std::memcpy(&o0, vp + d0, 2);
                            std::memcpy(&o1, vp + d1, 2);
                            std::memcpy(&o2, vp + d2, 2);
                            std::memcpy(&o3, vp + d3, 2);
                            diff |= (o0 ^ n0) | (o1 ^ n1) | (o2 ^ n2) | (o3 ^ n3);
                            std::memcpy(vp + d0, &n0, 2);
                            std::memcpy(vp + d1, &n1, 2);
                            std::memcpy(vp + d2, &n2, 2);
                            std::memcpy(vp + d3, &n3, 2);
                        }
                        for (; k < chunk; ++k) {
                            uint16_t o;
                            std::memcpy(&o, vp + lp[k], 2);
                            diff |= (o ^ s[i + k]);
                            std::memcpy(vp + lp[k], &s[i + k], 2);
                        }
                    } else {
                        for (uint32_t k = 0; k < chunk; ++k) {
                            const uint32_t a = (pg_base + lp[k]) & GS_VRAM_MASK;
                            uint16_t o;
                            std::memcpy(&o, vram_ + a, 2);
                            diff |= (o ^ s[i + k]);
                            std::memcpy(vram_ + a, &s[i + k], 2);
                        }
                    }
                    mark_span_touched(pg_base, diff != 0u);
                    x += chunk;
                    i += chunk;
                }
                pos += run;
                trx_x_ += run;
                if (trx_x_ >= trx_w_) { trx_x_ = 0; ++trx_y_; }
            }
            break;
        }
        case GsPsm::PSMT8: {
            const uint32_t pr = pages_per_row(trx_dbw_, 128u);
            const auto* src = reinterpret_cast<const uint8_t*>(qwords);
            const size_t total = qword_count * 8u;
            size_t pos = 0;
#if defined(__aarch64__)
            // ARM64 NEON 4-row 64B-column fast path: 16x4 texels = 1 contiguous GS column (ZERO LUT reads!)
            while (trx_x_ == 0u && trx_y_ + 4u <= trx_h_ && ((trx_dsay_ + trx_y_) & 3u) == 0u &&
                   pos + static_cast<size_t>(trx_w_) * 4u <= total &&
                   (trx_dsax_ & 15u) == 0u && (trx_w_ & 15u) == 0u && trx_w_ > 0u) {
                const uint32_t y0 = (trx_dsay_ + trx_y_) & 0x7FFu;
                const uint32_t py_off = (y0 >> 6) * pr;
                const uint32_t by = (y0 >> 4) & 3u;
                const uint32_t col = (y0 & 15u) >> 2;
                const uint32_t col_off = col * 64u;
                const bool odd_col = (col & 1u) != 0u;
                const uint8_t* s0 = src + pos;
                const uint8_t* s1 = s0 + trx_w_;
                const uint8_t* s2 = s1 + trx_w_;
                const uint8_t* s3 = s2 + trx_w_;
                uint32_t x = trx_dsax_;
                uint32_t i = 0;
                while (i < trx_w_) {
                    const uint32_t gx = x & 0x7FFu;
                    const uint32_t pg_base = (base + ((gx >> 7) + py_off) * GS_PAGE_SIZE) & GS_VRAM_MASK;
                    const uint32_t in_pg = gx & 127u;
                    const uint32_t chunk = std::min<uint32_t>(trx_w_ - i, 128u - in_pg);
                    if (pg_base + GS_PAGE_SIZE <= GS_VRAM_SIZE) {
                        uint8_t* vp = vram_ + pg_base;
                        uint32x4_t diff_v = vdupq_n_u32(0);
                        for (uint32_t k = 0; k < chunk; k += 16u) {
                            const uint32_t bx = (in_pg + k) >> 4;
                            uint32_t* cp = reinterpret_cast<uint32_t*>(vp + static_cast<uint32_t>(kBlockCT32[by][bx]) * 256u + col_off);
                            uint8x16_t p0 = vld1q_u8(s0 + i + k);
                            uint8x16_t p1 = vld1q_u8(s1 + i + k);
                            uint8x16_t p2 = vld1q_u8(s2 + i + k);
                            uint8x16_t p3 = vld1q_u8(s3 + i + k);
                            if (odd_col) {
                                p0 = vreinterpretq_u8_u32(vrev64q_u32(vreinterpretq_u32_u8(p0)));
                                p1 = vreinterpretq_u8_u32(vrev64q_u32(vreinterpretq_u32_u8(p1)));
                            } else {
                                p2 = vreinterpretq_u8_u32(vrev64q_u32(vreinterpretq_u32_u8(p2)));
                                p3 = vreinterpretq_u8_u32(vrev64q_u32(vreinterpretq_u32_u8(p3)));
                            }
                            const uint16x8_t a02 = vreinterpretq_u16_u8(vzip1q_u8(p0, p2));
                            const uint16x8_t b02 = vreinterpretq_u16_u8(vzip2q_u8(p0, p2));
                            const uint32x4_t w02_lo = vreinterpretq_u32_u16(vzip1q_u16(a02, b02));
                            const uint32x4_t w02_hi = vreinterpretq_u32_u16(vzip2q_u16(a02, b02));
                            const uint16x8_t a13 = vreinterpretq_u16_u8(vzip1q_u8(p1, p3));
                            const uint16x8_t b13 = vreinterpretq_u16_u8(vzip2q_u8(p1, p3));
                            const uint32x4_t w13_lo = vreinterpretq_u32_u16(vzip1q_u16(a13, b13));
                            const uint32x4_t w13_hi = vreinterpretq_u32_u16(vzip2q_u16(a13, b13));
                            const uint32x4_t n0 = vcombine_u32(vget_low_u32(w02_lo),  vget_low_u32(w13_lo));
                            const uint32x4_t n1 = vcombine_u32(vget_high_u32(w02_lo), vget_high_u32(w13_lo));
                            const uint32x4_t n2 = vcombine_u32(vget_low_u32(w02_hi),  vget_low_u32(w13_hi));
                            const uint32x4_t n3 = vcombine_u32(vget_high_u32(w02_hi), vget_high_u32(w13_hi));
                            const uint32x4_t o0 = vld1q_u32(cp + 0);
                            const uint32x4_t o1 = vld1q_u32(cp + 4);
                            const uint32x4_t o2 = vld1q_u32(cp + 8);
                            const uint32x4_t o3 = vld1q_u32(cp + 12);
                            diff_v = vorrq_u32(diff_v, vorrq_u32(vorrq_u32(veorq_u32(o0, n0), veorq_u32(o1, n1)),
                                                                 vorrq_u32(veorq_u32(o2, n2), veorq_u32(o3, n3))));
                            vst1q_u32(cp + 0,  n0);
                            vst1q_u32(cp + 4,  n1);
                            vst1q_u32(cp + 8,  n2);
                            vst1q_u32(cp + 12, n3);
                        }
                        mark_span_touched(pg_base, vmaxvq_u32(diff_v) != 0u);
                    } else {
                        const uint8_t* rows[4] = {s0 + i, s1 + i, s2 + i, s3 + i};
                        uint32_t diff = 0;
                        for (uint32_t rr = 0; rr < 4u; ++rr) {
                            const uint16_t* lp = lut.t8[(y0 + rr) & 63u] + in_pg;
                            for (uint32_t k = 0; k < chunk; ++k) {
                                const uint32_t a = (pg_base + lp[k]) & GS_VRAM_MASK;
                                diff |= (vram_[a] ^ rows[rr][k]);
                                vram_[a] = rows[rr][k];
                            }
                        }
                        mark_span_touched(pg_base, diff != 0u);
                    }
                    x += chunk;
                    i += chunk;
                }
                pos += static_cast<size_t>(trx_w_) * 4u;
                trx_y_ += 4u;
            }
#endif
            while (pos < total && trx_y_ < trx_h_) {
                const uint32_t y = (trx_dsay_ + trx_y_) & 0x7FFu;
                const uint32_t py_off = (y >> 6) * pr;
                const uint16_t* rlut = lut.t8[y & 63u];
                const uint32_t run = static_cast<uint32_t>(std::min<size_t>(trx_w_ - trx_x_, total - pos));
                uint32_t x = trx_dsax_ + trx_x_;
                const uint8_t* s = src + pos;
                uint32_t i = 0;
                while (i < run) {
                    const uint32_t gx = x & 0x7FFu;
                    const uint32_t pg_base = (base + ((gx >> 7) + py_off) * GS_PAGE_SIZE) & GS_VRAM_MASK;
                    const uint32_t in_pg = gx & 127u;
                    const uint32_t chunk = std::min<uint32_t>(run - i, 128u - in_pg);
                    const uint16_t* lp = rlut + in_pg;
                    uint32_t diff = 0;
                    if (pg_base + GS_PAGE_SIZE <= GS_VRAM_SIZE) {
                        uint8_t* vp = vram_ + pg_base;
                        uint32_t k = 0;
                        // Unrolled 16-texel PSMT8 swizzle (all 16 dest bytes distinct -> full M1 Pro store ILP!)
                        for (; k + 16u <= chunk; k += 16u) {
                            uint64_t nw0, nw1;
                            std::memcpy(&nw0, s + i + k, 8);
                            std::memcpy(&nw1, s + i + k + 8, 8);
                            const uint32_t d0 = lp[k + 0], d1 = lp[k + 1], d2 = lp[k + 2], d3 = lp[k + 3];
                            const uint32_t d4 = lp[k + 4], d5 = lp[k + 5], d6 = lp[k + 6], d7 = lp[k + 7];
                            const uint8_t n0 = static_cast<uint8_t>(nw0),       n1 = static_cast<uint8_t>(nw0 >> 8);
                            const uint8_t n2 = static_cast<uint8_t>(nw0 >> 16), n3 = static_cast<uint8_t>(nw0 >> 24);
                            const uint8_t n4 = static_cast<uint8_t>(nw0 >> 32), n5 = static_cast<uint8_t>(nw0 >> 40);
                            const uint8_t n6 = static_cast<uint8_t>(nw0 >> 48), n7 = static_cast<uint8_t>(nw0 >> 56);
                            diff |= (vp[d0] ^ n0) | (vp[d1] ^ n1) | (vp[d2] ^ n2) | (vp[d3] ^ n3) |
                                    (vp[d4] ^ n4) | (vp[d5] ^ n5) | (vp[d6] ^ n6) | (vp[d7] ^ n7);
                            vp[d0] = n0; vp[d1] = n1; vp[d2] = n2; vp[d3] = n3;
                            vp[d4] = n4; vp[d5] = n5; vp[d6] = n6; vp[d7] = n7;
                            const uint32_t d8  = lp[k + 8],  d9  = lp[k + 9],  d10 = lp[k + 10], d11 = lp[k + 11];
                            const uint32_t d12 = lp[k + 12], d13 = lp[k + 13], d14 = lp[k + 14], d15 = lp[k + 15];
                            const uint8_t n8  = static_cast<uint8_t>(nw1),       n9  = static_cast<uint8_t>(nw1 >> 8);
                            const uint8_t n10 = static_cast<uint8_t>(nw1 >> 16), n11 = static_cast<uint8_t>(nw1 >> 24);
                            const uint8_t n12 = static_cast<uint8_t>(nw1 >> 32), n13 = static_cast<uint8_t>(nw1 >> 40);
                            const uint8_t n14 = static_cast<uint8_t>(nw1 >> 48), n15 = static_cast<uint8_t>(nw1 >> 56);
                            diff |= (vp[d8]  ^ n8)  | (vp[d9]  ^ n9)  | (vp[d10] ^ n10) | (vp[d11] ^ n11) |
                                    (vp[d12] ^ n12) | (vp[d13] ^ n13) | (vp[d14] ^ n14) | (vp[d15] ^ n15);
                            vp[d8]  = n8;  vp[d9]  = n9;  vp[d10] = n10; vp[d11] = n11;
                            vp[d12] = n12; vp[d13] = n13; vp[d14] = n14; vp[d15] = n15;
                        }
                        for (; k + 8u <= chunk; k += 8u) {
                            uint64_t nw;
                            std::memcpy(&nw, s + i + k, 8);
                            const uint32_t d0 = lp[k + 0], d1 = lp[k + 1], d2 = lp[k + 2], d3 = lp[k + 3];
                            const uint32_t d4 = lp[k + 4], d5 = lp[k + 5], d6 = lp[k + 6], d7 = lp[k + 7];
                            const uint8_t n0 = static_cast<uint8_t>(nw);
                            const uint8_t n1 = static_cast<uint8_t>(nw >> 8);
                            const uint8_t n2 = static_cast<uint8_t>(nw >> 16);
                            const uint8_t n3 = static_cast<uint8_t>(nw >> 24);
                            const uint8_t n4 = static_cast<uint8_t>(nw >> 32);
                            const uint8_t n5 = static_cast<uint8_t>(nw >> 40);
                            const uint8_t n6 = static_cast<uint8_t>(nw >> 48);
                            const uint8_t n7 = static_cast<uint8_t>(nw >> 56);
                            diff |= (vp[d0] ^ n0) | (vp[d1] ^ n1) | (vp[d2] ^ n2) | (vp[d3] ^ n3) |
                                    (vp[d4] ^ n4) | (vp[d5] ^ n5) | (vp[d6] ^ n6) | (vp[d7] ^ n7);
                            vp[d0] = n0; vp[d1] = n1; vp[d2] = n2; vp[d3] = n3;
                            vp[d4] = n4; vp[d5] = n5; vp[d6] = n6; vp[d7] = n7;
                        }
                        for (; k < chunk; ++k) {
                            const uint8_t n = s[i + k];
                            diff |= (vp[lp[k]] ^ n);
                            vp[lp[k]] = n;
                        }
                    } else {
                        for (uint32_t k = 0; k < chunk; ++k) {
                            const uint32_t a = (pg_base + lp[k]) & GS_VRAM_MASK;
                            const uint8_t n = s[i + k];
                            diff |= (vram_[a] ^ n);
                            vram_[a] = n;
                        }
                    }
                    mark_span_touched(pg_base, diff != 0u);
                    x += chunk;
                    i += chunk;
                }
                pos += run;
                trx_x_ += run;
                if (trx_x_ >= trx_w_) { trx_x_ = 0; ++trx_y_; }
            }
            break;
        }
        case GsPsm::PSMT4: {
            const uint32_t pr = pages_per_row(trx_dbw_, 128u);
            const auto* src_b = reinterpret_cast<const uint8_t*>(qwords);
            const size_t total = qword_count * 16u;
            size_t pos = 0;
#if defined(__aarch64__)
            // ARM64 NEON 4-row 64B-column fast path: 32x4 nibbles = 1 contiguous GS column (ZERO nibble RMW or LUT reads!)
            while (trx_x_ == 0u && trx_y_ + 4u <= trx_h_ && ((trx_dsay_ + trx_y_) & 3u) == 0u &&
                   (pos & 1u) == 0u && pos + static_cast<size_t>(trx_w_) * 4u <= total &&
                   (trx_dsax_ & 31u) == 0u && (trx_w_ & 31u) == 0u && trx_w_ > 0u) {
                const uint32_t y0 = (trx_dsay_ + trx_y_) & 0x7FFu;
                const uint32_t py_off = (y0 >> 7) * pr;
                const uint32_t by = (y0 >> 4) & 7u;
                const uint32_t col = (y0 & 15u) >> 2;
                const uint32_t col_off = col * 64u;
                const bool odd_col = (col & 1u) != 0u;
                const size_t row_bytes = trx_w_ >> 1;
                const uint8_t* s0 = src_b + (pos >> 1);
                const uint8_t* s1 = s0 + row_bytes;
                const uint8_t* s2 = s1 + row_bytes;
                const uint8_t* s3 = s2 + row_bytes;
                const uint8x16_t mask_lo = vdupq_n_u8(0x0Fu);
                const uint8x16_t mask_hi = vdupq_n_u8(0xF0u);
                uint32_t x = trx_dsax_;
                uint32_t i = 0;
                while (i < trx_w_) {
                    const uint32_t gx = x & 0x7FFu;
                    const uint32_t pg_base = (base + ((gx >> 7) + py_off) * GS_PAGE_SIZE) & GS_VRAM_MASK;
                    const uint32_t in_pg = gx & 127u;
                    const uint32_t chunk = std::min<uint32_t>(trx_w_ - i, 128u - in_pg);
                    if (pg_base + GS_PAGE_SIZE <= GS_VRAM_SIZE) {
                        uint8_t* vp = vram_ + pg_base;
                        uint32x4_t diff_v = vdupq_n_u32(0);
                        for (uint32_t k = 0; k < chunk; k += 32u) {
                            const uint32_t bx = (in_pg + k) >> 5;
                            const size_t boff = (i + k) >> 1;
                            uint32_t* cp = reinterpret_cast<uint32_t*>(vp + static_cast<uint32_t>(kBlockCT16[by][bx]) * 256u + col_off);
                            uint8x16_t p0 = vld1q_u8(s0 + boff);
                            uint8x16_t p1 = vld1q_u8(s1 + boff);
                            uint8x16_t p2 = vld1q_u8(s2 + boff);
                            uint8x16_t p3 = vld1q_u8(s3 + boff);
                            if (odd_col) {
                                p0 = vreinterpretq_u8_u16(vrev32q_u16(vreinterpretq_u16_u8(p0)));
                                p1 = vreinterpretq_u8_u16(vrev32q_u16(vreinterpretq_u16_u8(p1)));
                            } else {
                                p2 = vreinterpretq_u8_u16(vrev32q_u16(vreinterpretq_u16_u8(p2)));
                                p3 = vreinterpretq_u8_u16(vrev32q_u16(vreinterpretq_u16_u8(p3)));
                            }
                            const uint8x16_t e02 = vorrq_u8(vandq_u8(p0, mask_lo), vshlq_n_u8(p2, 4));
                            const uint8x16_t o02 = vorrq_u8(vshrq_n_u8(p0, 4), vandq_u8(p2, mask_hi));
                            const uint8x16_t b02_0 = vzip1q_u8(e02, o02);
                            const uint8x16_t b02_1 = vzip2q_u8(e02, o02);
                            const uint16x8_t u02_01 = vreinterpretq_u16_u8(vzip1q_u8(b02_0, vextq_u8(b02_0, b02_0, 8)));
                            const uint16x8_t u02_23 = vreinterpretq_u16_u8(vzip1q_u8(b02_1, vextq_u8(b02_1, b02_1, 8)));
                            const uint32x4_t w02_lo = vreinterpretq_u32_u16(vzip1q_u16(u02_01, u02_23));
                            const uint32x4_t w02_hi = vreinterpretq_u32_u16(vzip2q_u16(u02_01, u02_23));

                            const uint8x16_t e13 = vorrq_u8(vandq_u8(p1, mask_lo), vshlq_n_u8(p3, 4));
                            const uint8x16_t o13 = vorrq_u8(vshrq_n_u8(p1, 4), vandq_u8(p3, mask_hi));
                            const uint8x16_t b13_0 = vzip1q_u8(e13, o13);
                            const uint8x16_t b13_1 = vzip2q_u8(e13, o13);
                            const uint16x8_t u13_01 = vreinterpretq_u16_u8(vzip1q_u8(b13_0, vextq_u8(b13_0, b13_0, 8)));
                            const uint16x8_t u13_23 = vreinterpretq_u16_u8(vzip1q_u8(b13_1, vextq_u8(b13_1, b13_1, 8)));
                            const uint32x4_t w13_lo = vreinterpretq_u32_u16(vzip1q_u16(u13_01, u13_23));
                            const uint32x4_t w13_hi = vreinterpretq_u32_u16(vzip2q_u16(u13_01, u13_23));

                            const uint32x4_t n0 = vcombine_u32(vget_low_u32(w02_lo),  vget_low_u32(w13_lo));
                            const uint32x4_t n1 = vcombine_u32(vget_high_u32(w02_lo), vget_high_u32(w13_lo));
                            const uint32x4_t n2 = vcombine_u32(vget_low_u32(w02_hi),  vget_low_u32(w13_hi));
                            const uint32x4_t n3 = vcombine_u32(vget_high_u32(w02_hi), vget_high_u32(w13_hi));
                            const uint32x4_t o0 = vld1q_u32(cp + 0);
                            const uint32x4_t o1 = vld1q_u32(cp + 4);
                            const uint32x4_t o2 = vld1q_u32(cp + 8);
                            const uint32x4_t o3 = vld1q_u32(cp + 12);
                            diff_v = vorrq_u32(diff_v, vorrq_u32(vorrq_u32(veorq_u32(o0, n0), veorq_u32(o1, n1)),
                                                                 vorrq_u32(veorq_u32(o2, n2), veorq_u32(o3, n3))));
                            vst1q_u32(cp + 0,  n0);
                            vst1q_u32(cp + 4,  n1);
                            vst1q_u32(cp + 8,  n2);
                            vst1q_u32(cp + 12, n3);
                        }
                        mark_span_touched(pg_base, vmaxvq_u32(diff_v) != 0u);
                    } else {
                        uint32_t diff = 0;
                        for (uint32_t rr = 0; rr < 4u; ++rr) {
                            const uint32_t yr = (y0 + rr) & 127u;
                            const bool hi_n = (yr & 2u) != 0u;
                            const uint32_t sh = hi_n ? 4u : 0u;
                            const uint8_t clr = hi_n ? 0x0Fu : 0xF0u;
                            const uint16_t* bp_r = lut.t4_byte[yr] + in_pg;
                            const size_t row_pos = pos + static_cast<size_t>(rr) * trx_w_ + i;
                            for (uint32_t k = 0; k < chunk; ++k) {
                                const size_t np = row_pos + k;
                                const uint8_t px = static_cast<uint8_t>((src_b[np >> 1] >> ((np & 1u) << 2)) & 0x0Fu);
                                const uint32_t addr = (pg_base + bp_r[k]) & GS_VRAM_MASK;
                                const uint8_t old_b = vram_[addr];
                                const uint8_t nb = static_cast<uint8_t>((old_b & clr) | (px << sh));
                                diff |= (old_b ^ nb);
                                vram_[addr] = nb;
                            }
                        }
                        mark_span_touched(pg_base, diff != 0u);
                    }
                    x += chunk;
                    i += chunk;
                }
                pos += static_cast<size_t>(trx_w_) * 4u;
                trx_y_ += 4u;
            }
#endif
            while (pos < total && trx_y_ < trx_h_) {
                const uint32_t y = (trx_dsay_ + trx_y_) & 0x7FFu;
                const uint32_t py_off = (y >> 7) * pr;
                // Row-invariant nibble position: ((y >> 1) & 1) == 0 -> low nibble (0x0F), 1 -> high nibble (0xF0)!
                const bool hi_nib = ((y & 2u) != 0u);
                const uint32_t row_shift = hi_nib ? 4u : 0u;
                const uint8_t  row_clr   = hi_nib ? 0x0Fu : 0xF0u;
                const uint16_t* blut = lut.t4_byte[y & 127u];
                const uint32_t run = static_cast<uint32_t>(std::min<size_t>(trx_w_ - trx_x_, total - pos));
                uint32_t x = trx_dsax_ + trx_x_;
                uint32_t i = 0;
                while (i < run) {
                    const uint32_t gx = x & 0x7FFu;
                    const uint32_t pg_base = (base + ((gx >> 7) + py_off) * GS_PAGE_SIZE) & GS_VRAM_MASK;
                    const uint32_t in_pg = gx & 127u;
                    const uint32_t chunk = std::min<uint32_t>(run - i, 128u - in_pg);
                    const uint16_t* bp = blut + in_pg;
                    uint32_t diff = 0;
                    if (pg_base + GS_PAGE_SIZE <= GS_VRAM_SIZE) {
                        uint8_t* vp = vram_ + pg_base;
                        uint32_t k = 0;
                        // Align source nibble stream to even nibble boundary so 8 nibbles = 1 32-bit load!
                        if (((pos + i) & 1u) != 0u && k < chunk) {
                            const size_t np = pos + i;
                            const uint8_t px = static_cast<uint8_t>((src_b[np >> 1] >> 4) & 0x0Fu);
                            uint8_t& dst_b = vp[bp[0]];
                            const uint8_t nb = static_cast<uint8_t>((dst_b & row_clr) | (px << row_shift));
                            diff |= (dst_b ^ nb);
                            dst_b = nb;
                            k = 1u;
                        }
                        // All 8 consecutive t4_byte[y][x+0..7] addresses are provably distinct -> 8x unrolled ILP!
                        if (!hi_nib) {
                            for (; k + 8u <= chunk; k += 8u) {
                                uint32_t sw;
                                std::memcpy(&sw, src_b + ((pos + i + k) >> 1), 4);
                                const uint32_t b0 = bp[k + 0], b1 = bp[k + 1], b2 = bp[k + 2], b3 = bp[k + 3];
                                const uint32_t b4 = bp[k + 4], b5 = bp[k + 5], b6 = bp[k + 6], b7 = bp[k + 7];
                                const uint8_t o0 = vp[b0], o1 = vp[b1], o2 = vp[b2], o3 = vp[b3];
                                const uint8_t o4 = vp[b4], o5 = vp[b5], o6 = vp[b6], o7 = vp[b7];
                                const uint8_t n0 = static_cast<uint8_t>((o0 & 0xF0u) | (sw & 0x0Fu));
                                const uint8_t n1 = static_cast<uint8_t>((o1 & 0xF0u) | ((sw >> 4) & 0x0Fu));
                                const uint8_t n2 = static_cast<uint8_t>((o2 & 0xF0u) | ((sw >> 8) & 0x0Fu));
                                const uint8_t n3 = static_cast<uint8_t>((o3 & 0xF0u) | ((sw >> 12) & 0x0Fu));
                                const uint8_t n4 = static_cast<uint8_t>((o4 & 0xF0u) | ((sw >> 16) & 0x0Fu));
                                const uint8_t n5 = static_cast<uint8_t>((o5 & 0xF0u) | ((sw >> 20) & 0x0Fu));
                                const uint8_t n6 = static_cast<uint8_t>((o6 & 0xF0u) | ((sw >> 24) & 0x0Fu));
                                const uint8_t n7 = static_cast<uint8_t>((o7 & 0xF0u) | ((sw >> 28) & 0x0Fu));
                                diff |= (o0 ^ n0) | (o1 ^ n1) | (o2 ^ n2) | (o3 ^ n3) |
                                        (o4 ^ n4) | (o5 ^ n5) | (o6 ^ n6) | (o7 ^ n7);
                                vp[b0] = n0; vp[b1] = n1; vp[b2] = n2; vp[b3] = n3;
                                vp[b4] = n4; vp[b5] = n5; vp[b6] = n6; vp[b7] = n7;
                            }
                        } else {
                            for (; k + 8u <= chunk; k += 8u) {
                                uint32_t sw;
                                std::memcpy(&sw, src_b + ((pos + i + k) >> 1), 4);
                                const uint32_t b0 = bp[k + 0], b1 = bp[k + 1], b2 = bp[k + 2], b3 = bp[k + 3];
                                const uint32_t b4 = bp[k + 4], b5 = bp[k + 5], b6 = bp[k + 6], b7 = bp[k + 7];
                                const uint8_t o0 = vp[b0], o1 = vp[b1], o2 = vp[b2], o3 = vp[b3];
                                const uint8_t o4 = vp[b4], o5 = vp[b5], o6 = vp[b6], o7 = vp[b7];
                                const uint8_t n0 = static_cast<uint8_t>((o0 & 0x0Fu) | ((sw << 4) & 0xF0u));
                                const uint8_t n1 = static_cast<uint8_t>((o1 & 0x0Fu) | (sw & 0xF0u));
                                const uint8_t n2 = static_cast<uint8_t>((o2 & 0x0Fu) | ((sw >> 4) & 0xF0u));
                                const uint8_t n3 = static_cast<uint8_t>((o3 & 0x0Fu) | ((sw >> 8) & 0xF0u));
                                const uint8_t n4 = static_cast<uint8_t>((o4 & 0x0Fu) | ((sw >> 12) & 0xF0u));
                                const uint8_t n5 = static_cast<uint8_t>((o5 & 0x0Fu) | ((sw >> 16) & 0xF0u));
                                const uint8_t n6 = static_cast<uint8_t>((o6 & 0x0Fu) | ((sw >> 20) & 0xF0u));
                                const uint8_t n7 = static_cast<uint8_t>((o7 & 0x0Fu) | ((sw >> 24) & 0xF0u));
                                diff |= (o0 ^ n0) | (o1 ^ n1) | (o2 ^ n2) | (o3 ^ n3) |
                                        (o4 ^ n4) | (o5 ^ n5) | (o6 ^ n6) | (o7 ^ n7);
                                vp[b0] = n0; vp[b1] = n1; vp[b2] = n2; vp[b3] = n3;
                                vp[b4] = n4; vp[b5] = n5; vp[b6] = n6; vp[b7] = n7;
                            }
                        }
                        for (; k < chunk; ++k) {
                            const size_t np = pos + i + k;
                            const uint8_t px = static_cast<uint8_t>((src_b[np >> 1] >> ((np & 1u) << 2)) & 0x0Fu);
                            uint8_t& dst_b = vp[bp[k]];
                            const uint8_t nb = static_cast<uint8_t>((dst_b & row_clr) | (px << row_shift));
                            diff |= (dst_b ^ nb);
                            dst_b = nb;
                        }
                    } else {
                        for (uint32_t k = 0; k < chunk; ++k) {
                            const size_t np = pos + i + k;
                            const uint8_t px = static_cast<uint8_t>((src_b[np >> 1] >> ((np & 1u) << 2)) & 0x0Fu);
                            const uint32_t addr = (pg_base + bp[k]) & GS_VRAM_MASK;
                            const uint8_t old_b = vram_[addr];
                            const uint8_t nb = static_cast<uint8_t>((old_b & row_clr) | (px << row_shift));
                            diff |= (old_b ^ nb);
                            vram_[addr] = nb;
                        }
                    }
                    mark_span_touched(pg_base, diff != 0u);
                    x += chunk;
                    i += chunk;
                }
                pos += run;
                trx_x_ += run;
                if (trx_x_ >= trx_w_) { trx_x_ = 0; ++trx_y_; }
            }
            break;
        }
        case GsPsm::PSMT8H:
        case GsPsm::PSMT4HL:
        case GsPsm::PSMT4HH: {
            const int per_qw = (trx_dpsm_ == GsPsm::PSMT8H) ? 8 : 16;
            const int shift_step = (trx_dpsm_ == GsPsm::PSMT8H) ? 8 : 4;
            const uint8_t mask = (trx_dpsm_ == GsPsm::PSMT8H) ? 0xFFu : 0x0Fu;
            for (size_t qi = 0; qi < qword_count && trx_y_ < trx_h_; ++qi) {
                const uint64_t qw = qwords[qi];
                for (int k = 0; k < per_qw && trx_y_ < trx_h_; ++k) {
                    const uint8_t px = static_cast<uint8_t>((qw >> (k * shift_step)) & mask);
                    const uint32_t x = (trx_dsax_ + trx_x_) & 0x7FFu;
                    const uint32_t y = (trx_dsay_ + trx_y_) & 0x7FFu;
                    const uint32_t addr = swizzle_addr_ct32(trx_dbp_, trx_dbw_, x, y);
                    const uint8_t old_b = vram_[(addr + 3u) & GS_VRAM_MASK];
                    write_texel8(trx_dbp_, trx_dbw_, trx_dpsm_, x, y, px);
                    mark_addr_touched(addr, vram_[(addr + 3u) & GS_VRAM_MASK] != old_b);
                    if (++trx_x_ >= trx_w_) { trx_x_ = 0; ++trx_y_; }
                }
            }
            break;
        }
        default:
            break;
    }

    if (trx_y_ >= trx_h_) {
        trxdir_ = 3u;
        ex.carry24_len = 0;
        ++transfer_count_;
    }

    bool any_changed = false;
    uint32_t min_tpg = GS_NUM_PAGES;
    uint32_t max_tpg = 0;
    for (uint32_t wi = 0; wi < 8u; ++wi) {
        uint64_t dm = dirty_mask[wi];
        while (dm != 0ULL) {
            const uint32_t pg = (wi << 6) | static_cast<uint32_t>(__builtin_ctzll(dm));
            ++page_gen_[pg];
            ++ex.vq_ext_gen[pg];
            any_changed = true;
            dm &= (dm - 1ULL);
        }
        uint64_t tm = touched_mask[wi];
        if (tm != 0ULL) {
            const uint32_t lo = (wi << 6) | static_cast<uint32_t>(__builtin_ctzll(tm));
            const uint32_t hi = (wi << 6) | static_cast<uint32_t>(63 - __builtin_clzll(tm));
            if (lo < min_tpg) min_tpg = lo;
            if (hi > max_tpg) max_tpg = hi;
        }
    }
    if (any_changed) {
        ++vram_gen_;
        ex.clear_snaps();
    }
    if (min_tpg <= max_tpg && renderer_) {
        renderer_->on_vram_write(min_tpg << 13, (max_tpg - min_tpg + 1u) << 13, texflush_epoch_);
    }
}

uint64_t Gs::read_hwreg() {
    if (trxdir_ != 1u || trx_w_ == 0 || trx_h_ == 0) return 0;
    GsExtras& ex = *extras_;
    uint64_t out = 0;

    switch (trx_spsm_) {
        case GsPsm::PSMCT32:
        case GsPsm::PSMZ32: {
            for (int k = 0; k < 2 && ex.lh_y < trx_h_; ++k) {
                const uint32_t px = read_pixel32(trx_sbp_, trx_sbw_, trx_spsm_,
                                                 (trx_ssax_ + ex.lh_x) & 0x7FFu,
                                                 (trx_ssay_ + ex.lh_y) & 0x7FFu);
                out |= static_cast<uint64_t>(px) << (k * 32);
                if (++ex.lh_x >= trx_w_) { ex.lh_x = 0; ++ex.lh_y; }
            }
            break;
        }
        case GsPsm::PSMCT16:
        case GsPsm::PSMCT16S:
        case GsPsm::PSMZ16:
        case GsPsm::PSMZ16S: {
            for (int k = 0; k < 4 && ex.lh_y < trx_h_; ++k) {
                const uint32_t px = read_pixel32(trx_sbp_, trx_sbw_, trx_spsm_,
                                                 (trx_ssax_ + ex.lh_x) & 0x7FFu,
                                                 (trx_ssay_ + ex.lh_y) & 0x7FFu) & 0xFFFFu;
                out |= static_cast<uint64_t>(px) << (k * 16);
                if (++ex.lh_x >= trx_w_) { ex.lh_x = 0; ++ex.lh_y; }
            }
            break;
        }
        case GsPsm::PSMT8:
        case GsPsm::PSMT8H: {
            for (int k = 0; k < 8 && ex.lh_y < trx_h_; ++k) {
                const uint8_t px = read_texel8(trx_sbp_, trx_sbw_, trx_spsm_,
                                               (trx_ssax_ + ex.lh_x) & 0x7FFu,
                                               (trx_ssay_ + ex.lh_y) & 0x7FFu);
                out |= static_cast<uint64_t>(px) << (k * 8);
                if (++ex.lh_x >= trx_w_) { ex.lh_x = 0; ++ex.lh_y; }
            }
            break;
        }
        case GsPsm::PSMT4:
        case GsPsm::PSMT4HL:
        case GsPsm::PSMT4HH: {
            for (int k = 0; k < 16 && ex.lh_y < trx_h_; ++k) {
                const uint8_t px = read_texel8(trx_sbp_, trx_sbw_, trx_spsm_,
                                               (trx_ssax_ + ex.lh_x) & 0x7FFu,
                                               (trx_ssay_ + ex.lh_y) & 0x7FFu) & 0x0Fu;
                out |= static_cast<uint64_t>(px) << (k * 4);
                if (++ex.lh_x >= trx_w_) { ex.lh_x = 0; ++ex.lh_y; }
            }
            break;
        }
        default:
            break;
    }

    if (ex.lh_y >= trx_h_) {
        trxdir_ = 3u;
    }
    return out;
}

// ============================================================================
// Internal GS Register Writes & Primitive Assembly
// ============================================================================

void Gs::write_reg(uint8_t reg, uint64_t val) {
    // Hot vertex/attribute fast-path (reg <= 0x0D: >95% of all GIF register writes in 3D gameplay!)
    if (reg <= 0x0Du) {
        switch (reg) {
            case GsReg::ST:
                cur_s_ = u32_to_f32(static_cast<uint32_t>(val & 0xFFFFFFFFu));
                cur_t_ = u32_to_f32(static_cast<uint32_t>(val >> 32));
                return;
            case GsReg::RGBAQ:
                cur_r_ = static_cast<uint8_t>(val & 0xFFu);
                cur_g_ = static_cast<uint8_t>((val >> 8) & 0xFFu);
                cur_b_ = static_cast<uint8_t>((val >> 16) & 0xFFu);
                cur_a_ = static_cast<uint8_t>((val >> 24) & 0xFFu);
                cur_q_ = u32_to_f32(static_cast<uint32_t>(val >> 32));
                return;
            case GsReg::XYZF2:
                submit_vertex(true, true, val);
                return;
            case GsReg::XYZ2:
                submit_vertex(true, false, val);
                return;
            case GsReg::UV:
                cur_u_ = static_cast<uint16_t>(val & 0x3FFFu);
                cur_v_ = static_cast<uint16_t>((val >> 16) & 0x3FFFu);
                return;
            case GsReg::XYZF3:
                submit_vertex(false, true, val);
                return;
            case GsReg::XYZ3:
                submit_vertex(false, false, val);
                return;
            case GsReg::FOG:
                cur_fog_ = static_cast<uint8_t>((val >> 56) & 0xFFu);
                return;
            case GsReg::PRIM: {
                const uint64_t pv = val & 0x7FFu;
                if (prim_ != pv) {
                    prim_ = pv;
                    ++state_dirty_gen_;
                }
                eff_prim_ = (prmodecont_ & 1u) ? prim_ : ((prim_ & 7u) | (prmode_ & ~7ULL));
                vqueue_len_ = 0;
                return;
            }
            case GsReg::TEX0_1:
                if (ctx_[0].tex0 != val) { ctx_[0].tex0 = val; ++state_dirty_gen_; }
                load_clut(val);
                return;
            case GsReg::TEX0_2:
                if (ctx_[1].tex0 != val) { ctx_[1].tex0 = val; ++state_dirty_gen_; }
                load_clut(val);
                return;
            case GsReg::CLAMP_1:
                if (ctx_[0].clamp != val) { ctx_[0].clamp = val; ++state_dirty_gen_; }
                return;
            case GsReg::CLAMP_2:
                if (ctx_[1].clamp != val) { ctx_[1].clamp = val; ++state_dirty_gen_; }
                return;
            default:
                return;
        }
    }

    auto set_state = [this](uint64_t& dst, uint64_t v) noexcept {
        if (dst != v) {
            dst = v;
            ++state_dirty_gen_;
        }
    };
    switch (reg) {
        case GsReg::TEX1_1: set_state(ctx_[0].tex1, val); break;
        case GsReg::TEX1_2: set_state(ctx_[1].tex1, val); break;
        case GsReg::TEX2_1:
        case GsReg::TEX2_2: {
            GsContext& c = ctx_[reg == GsReg::TEX2_2 ? 1 : 0];
            // TEX2 modifies PSM[25:20], CBP[50:37], CPSM[54:51], CSM[55], CSA[60:56], CLD[63:61]
            constexpr uint64_t kTex2Mask = (0x3FULL << 20) | (0x7FFFFFFULL << 37);
            set_state(c.tex0, (c.tex0 & ~kTex2Mask) | (val & kTex2Mask));
            load_clut(c.tex0);
            break;
        }
        case GsReg::XYOFFSET_1: set_state(ctx_[0].xyoffset, val); break;
        case GsReg::XYOFFSET_2: set_state(ctx_[1].xyoffset, val); break;
        case GsReg::PRMODECONT:
            set_state(prmodecont_, val & 1u);
            eff_prim_ = (prmodecont_ & 1u) ? prim_ : ((prim_ & 7u) | (prmode_ & ~7ULL));
            break;
        case GsReg::PRMODE:
            set_state(prmode_, val & 0x7F8u);
            eff_prim_ = (prmodecont_ & 1u) ? prim_ : ((prim_ & 7u) | (prmode_ & ~7ULL));
            break;
        case GsReg::TEXCLUT:    set_state(texclut_, val); break;
        case GsReg::SCANMSK:    set_state(scanmsk_, val & 3u); break;
        case GsReg::MIPTBP1_1:  set_state(ctx_[0].miptbp1, val); break;
        case GsReg::MIPTBP1_2:  set_state(ctx_[1].miptbp1, val); break;
        case GsReg::MIPTBP2_1:  set_state(ctx_[0].miptbp2, val); break;
        case GsReg::MIPTBP2_2:  set_state(ctx_[1].miptbp2, val); break;
        case GsReg::TEXA:       set_state(texa_, val); break;
        case GsReg::FOGCOL:     set_state(fogcol_, val & 0xFFFFFFu); break;
        case GsReg::TEXFLUSH:
            if (extras_->vq_dirty_any) flush_draws();
            ++texflush_epoch_;
            ++state_dirty_gen_;
            extras_->clear_snaps();
            if (renderer_) renderer_->on_texflush(texflush_epoch_);
            break;
        case GsReg::SCISSOR_1: set_state(ctx_[0].scissor, val); break;
        case GsReg::SCISSOR_2: set_state(ctx_[1].scissor, val); break;
        case GsReg::ALPHA_1:   set_state(ctx_[0].alpha, val); break;
        case GsReg::ALPHA_2:   set_state(ctx_[1].alpha, val); break;
        case GsReg::DIMX:      set_state(dimx_, val); break;
        case GsReg::DTHE:      set_state(dthe_, val & 1u); break;
        case GsReg::COLCLAMP:  set_state(colclamp_, val & 1u); break;
        case GsReg::TEST_1:    set_state(ctx_[0].test, val); break;
        case GsReg::TEST_2:    set_state(ctx_[1].test, val); break;
        case GsReg::PABE:      set_state(pabe_, val & 1u); break;
        case GsReg::FBA_1:     set_state(ctx_[0].fba, val & 1u); break;
        case GsReg::FBA_2:     set_state(ctx_[1].fba, val & 1u); break;
        case GsReg::FRAME_1:   set_state(ctx_[0].frame, val); break;
        case GsReg::FRAME_2:   set_state(ctx_[1].frame, val); break;
        case GsReg::ZBUF_1:    set_state(ctx_[0].zbuf, val); break;
        case GsReg::ZBUF_2:    set_state(ctx_[1].zbuf, val); break;
        case GsReg::BITBLTBUF:
            bitbltbuf_ = val;
            trx_sbp_  = static_cast<uint32_t>(val & 0x3FFFu);
            trx_sbw_  = static_cast<uint32_t>((val >> 16) & 0x3Fu);
            trx_spsm_ = static_cast<GsPsm>((val >> 24) & 0x3Fu);
            trx_dbp_  = static_cast<uint32_t>((val >> 32) & 0x3FFFu);
            trx_dbw_  = static_cast<uint32_t>((val >> 48) & 0x3Fu);
            trx_dpsm_ = static_cast<GsPsm>((val >> 56) & 0x3Fu);
            break;
        case GsReg::TRXPOS:
            trxpos_   = val;
            trx_ssax_ = static_cast<uint32_t>(val & 0x7FFu);
            trx_ssay_ = static_cast<uint32_t>((val >> 16) & 0x7FFu);
            trx_dsax_ = static_cast<uint32_t>((val >> 32) & 0x7FFu);
            trx_dsay_ = static_cast<uint32_t>((val >> 48) & 0x7FFu);
            break;
        case GsReg::TRXREG:
            trxreg_ = val;
            trx_w_  = static_cast<uint32_t>(val & 0xFFFu);
            trx_h_  = static_cast<uint32_t>((val >> 32) & 0xFFFu);
            break;
        case GsReg::TRXDIR: {
            trxdir_ = static_cast<uint32_t>(val & 3u);
            trx_x_ = 0;
            trx_y_ = 0;
            GsExtras& ex = *extras_;
            ex.carry24_len = 0;
            ex.lh_x = 0;
            ex.lh_y = 0;
            if (trxdir_ == 2u) {
                execute_local_to_local();
                trxdir_ = 3u;
            }
            break;
        }
        case GsReg::HWREG:
            write_hwreg(val);
            break;
        case GsReg::SIGNAL: {
            const uint32_t id   = static_cast<uint32_t>(val & 0xFFFFFFFFu);
            const uint32_t mask = static_cast<uint32_t>(val >> 32);
            const uint32_t cur_sig = static_cast<uint32_t>(siglblid_ & 0xFFFFFFFFu);
            const uint32_t next_sig = (cur_sig & ~mask) | (id & mask);
            siglblid_ = (siglblid_ & 0xFFFFFFFF00000000ULL) | next_sig;
            signal_irq(GsIrqEvent::SIGNAL, 1u << 0, 1u << 8);
            break;
        }
        case GsReg::FINISH:
            if (!pending_calls_.empty()) flush_draws();
            signal_irq(GsIrqEvent::FINISH, 1u << 1, 1u << 9);
            break;
        case GsReg::LABEL: {
            const uint32_t id   = static_cast<uint32_t>(val & 0xFFFFFFFFu);
            const uint32_t mask = static_cast<uint32_t>(val >> 32);
            const uint32_t cur_lbl = static_cast<uint32_t>(siglblid_ >> 32);
            const uint32_t next_lbl = (cur_lbl & ~mask) | (id & mask);
            siglblid_ = (siglblid_ & 0x00000000FFFFFFFFULL) | (static_cast<uint64_t>(next_lbl) << 32);
            break;
        }
        case GsReg::NOP:
        default:
            break;
    }
}

void Gs::submit_packed_3reg_burst(const uint8_t* ptr, size_t vert_count, bool is_xyzf, uint32_t& stq_q) {
    if (vert_count == 0u) return;
    const uint64_t eff_prim = eff_prim_;
    const GsPrimType ptype = static_cast<GsPrimType>(eff_prim & 7u);

    auto run_tri_burst = [&]<bool IsXyzf>() {
        const uint8_t ctx_idx = static_cast<uint8_t>((eff_prim >> 9) & 1u);
        const bool allow_unwrapped_32 = ((eff_prim & 0x100u) == 0u); // Only 3D perspective triangles (FST=0)
        const GsContext& c = ctx_[ctx_idx];
        const int32_t ofx = static_cast<int32_t>(c.xyoffset & 0xFFFFu);
        const int32_t ofy = static_cast<int32_t>((c.xyoffset >> 32) & 0xFFFFu);
        const uint16_t u_cur = cur_u_;
        const uint16_t v_cur = cur_v_;
        uint8_t fog_cur = cur_fog_;
        uint32_t q_bits = stq_q;

        bool batch_open = !pending_calls_.empty() &&
                          state_dirty_gen_ == last_call_gen_ &&
                          last_norm_type_ == static_cast<uint8_t>(GsPrimType::TRIANGLE);
        GsVertex* dst_base = nullptr;
        GsVertex* dst_cur  = nullptr;
        size_t    start_sz = pending_verts_.size();
        uint32_t  emitted_tris = 0;

        auto ensure_direct_buf = [&](size_t rem_verts) noexcept -> bool {
            if (dst_base) return true;
            start_sz = pending_verts_.size();
            dst_base = pending_verts_.alloc_uninit(rem_verts * 3u);
            dst_cur  = dst_base;
            return dst_base != nullptr;
        };

        auto decode_vert = [&](const uint8_t* vp, GsVertex& out, bool& out_kick) noexcept {
            uint32_t s_bits, t_bits;
            uint64_t c_lo, c_hi, p_lo, p_hi;
            std::memcpy(&s_bits, vp +  0u, 4);
            std::memcpy(&t_bits, vp +  4u, 4);
            std::memcpy(&q_bits, vp +  8u, 4);
            std::memcpy(&c_lo,   vp + 16u, 8);
            std::memcpy(&c_hi,   vp + 24u, 8);
            std::memcpy(&p_lo,   vp + 32u, 8);
            std::memcpy(&p_hi,   vp + 40u, 8);
            const uint32_t w0_u = static_cast<uint32_t>(p_lo);
            const uint32_t w1_u = static_cast<uint32_t>(p_lo >> 32);
            const bool out_of_16 = allow_unwrapped_32 && (((w0_u | w1_u) & 0xFFFF0000u) != 0u);
            if (__builtin_expect(!out_of_16, 1)) {
                out.ix = static_cast<int32_t>(w0_u & 0xFFFFu) - ofx;
                out.iy = static_cast<int32_t>(w1_u & 0xFFFFu) - ofy;
                out.pad_[0] = 0u;
            } else {
                const int64_t ux = static_cast<int64_t>(static_cast<int32_t>(w0_u)) - static_cast<int64_t>(ofx);
                const int64_t uy = static_cast<int64_t>(static_cast<int32_t>(w1_u)) - static_cast<int64_t>(ofy);
                out.ix = static_cast<int32_t>(std::clamp<int64_t>(ux, -1073741824LL, 1073741824LL));
                out.iy = static_cast<int32_t>(std::clamp<int64_t>(uy, -1073741824LL, 1073741824LL));
                out.pad_[0] = 1u;
            }
            if constexpr (IsXyzf) {
                out.z   = static_cast<uint32_t>((p_hi >> 4) & 0xFFFFFFu);
                out.fog = static_cast<uint8_t>((p_hi >> 36) & 0xFFu);
                fog_cur = out.fog;
            } else {
                out.z   = static_cast<uint32_t>(p_hi & 0xFFFFFFFFu);
                out.fog = fog_cur;
            }
            out.s = u32_to_f32(s_bits);
            out.t = u32_to_f32(t_bits);
            out.q = u32_to_f32(q_bits);
            out.u = u_cur;
            out.v = v_cur;
            out.r = static_cast<uint8_t>(c_lo & 0xFFu);
            out.g = static_cast<uint8_t>((c_lo >> 32) & 0xFFu);
            out.b = static_cast<uint8_t>(c_hi & 0xFFu);
            out.a = static_cast<uint8_t>((c_hi >> 32) & 0xFFu);
            out.pad_[1] = 0; out.pad_[2] = 0;
            out_kick = ((p_hi >> 47) & 1u) == 0u;
        };

        // 3-slot index ring: ZERO 96-byte v0=v1; v1=v2; shifts per vertex!
        GsVertex ring[3] = {vqueue_[0], vqueue_[1], vqueue_[2]};
        uint32_t r0 = 0u, r1 = 1u, r2 = 2u;
        uint32_t qlen = vqueue_len_;
        uint32_t last_slot = 0u;

        if (__builtin_expect(ptype == GsPrimType::TRIANGLE_STRIP, 1)) {
            size_t vi = 0;
            // Warm up until qlen == 3 and batch_open is established
            while (vi < vert_count && (!batch_open || qlen < 3u)) {
                bool kick = false;
                bool emit_now = false;
                if (qlen < 3u) {
                    const uint32_t slot = (qlen == 0u) ? r0 : ((qlen == 1u) ? r1 : r2);
                    decode_vert(ptr, ring[slot], kick);
                    last_slot = slot;
                    ++qlen;
                    emit_now = (qlen == 3u && kick);
                } else {
                    const uint32_t reuse = r0;
                    r0 = r1; r1 = r2; r2 = reuse;
                    decode_vert(ptr, ring[r2], kick);
                    last_slot = r2;
                    emit_now = kick;
                }
                ptr += 48u;
                ++vi;
                if (emit_now) {
                    if (batch_open) {
                        if (!ensure_direct_buf(vert_count - vi + 1u)) break;
                        dst_cur[0] = ring[r0];
                        dst_cur[1] = ring[r1];
                        dst_cur[2] = ring[r2];
                        dst_cur += 3;
                        ++emitted_tris;
                    } else {
                        vqueue_[0] = ring[r0];
                        vqueue_[1] = ring[r1];
                        vqueue_[2] = ring[r2];
                        vqueue_len_ = 3u;
                        flush_primitive();
                        batch_open = !pending_calls_.empty() &&
                                     state_dirty_gen_ == last_call_gen_ &&
                                     last_norm_type_ == static_cast<uint8_t>(GsPrimType::TRIANGLE);
                    }
                }
            }
            // Ultra-tight zero-shift, zero-branch streaming hot loop for remaining strip vertices!
            if (vi < vert_count && batch_open && ensure_direct_buf(vert_count - vi)) {
                for (; vi < vert_count; ++vi, ptr += 48u) {
                    const uint32_t reuse = r0;
                    r0 = r1; r1 = r2; r2 = reuse;
                    bool kick = false;
                    decode_vert(ptr, ring[r2], kick);
                    last_slot = r2;
                    if (__builtin_expect(kick, 1)) {
                        dst_cur[0] = ring[r0];
                        dst_cur[1] = ring[r1];
                        dst_cur[2] = ring[r2];
                        dst_cur += 3;
                        ++emitted_tris;
                    }
                }
            }
        } else if (ptype == GsPrimType::TRIANGLE) {
            for (size_t vi = 0; vi < vert_count; ++vi, ptr += 48u) {
                bool kick = false;
                const uint32_t slot = qlen;
                decode_vert(ptr, ring[slot], kick);
                last_slot = slot;
                ++qlen;
                if (qlen == 3u) {
                    if (kick) {
                        if (__builtin_expect(batch_open, 1)) {
                            if (!ensure_direct_buf(vert_count - vi)) break;
                            dst_cur[0] = ring[0];
                            dst_cur[1] = ring[1];
                            dst_cur[2] = ring[2];
                            dst_cur += 3;
                            ++emitted_tris;
                        } else {
                            vqueue_[0] = ring[0];
                            vqueue_[1] = ring[1];
                            vqueue_[2] = ring[2];
                            vqueue_len_ = 3u;
                            flush_primitive();
                            batch_open = !pending_calls_.empty() &&
                                         state_dirty_gen_ == last_call_gen_ &&
                                         last_norm_type_ == static_cast<uint8_t>(GsPrimType::TRIANGLE);
                        }
                    }
                    qlen = 0u;
                }
            }
        } else { // TRIANGLE_FAN
            for (size_t vi = 0; vi < vert_count; ++vi, ptr += 48u) {
                bool kick = false;
                bool emit_now = false;
                if (qlen < 3u) {
                    const uint32_t slot = (qlen == 0u) ? r0 : ((qlen == 1u) ? r1 : r2);
                    decode_vert(ptr, ring[slot], kick);
                    last_slot = slot;
                    ++qlen;
                    emit_now = (qlen == 3u && kick);
                } else {
                    const uint32_t reuse = r1;
                    r1 = r2; r2 = reuse;
                    decode_vert(ptr, ring[r2], kick);
                    last_slot = r2;
                    emit_now = kick;
                }
                if (emit_now) {
                    if (__builtin_expect(batch_open, 1)) {
                        if (!ensure_direct_buf(vert_count - vi)) break;
                        dst_cur[0] = ring[r0];
                        dst_cur[1] = ring[r1];
                        dst_cur[2] = ring[r2];
                        dst_cur += 3;
                        ++emitted_tris;
                    } else {
                        vqueue_[0] = ring[r0];
                        vqueue_[1] = ring[r1];
                        vqueue_[2] = ring[r2];
                        vqueue_len_ = 3u;
                        flush_primitive();
                        batch_open = !pending_calls_.empty() &&
                                     state_dirty_gen_ == last_call_gen_ &&
                                     last_norm_type_ == static_cast<uint8_t>(GsPrimType::TRIANGLE);
                    }
                }
            }
        }

        if (dst_base) {
            pending_verts_.shrink_to(start_sz + static_cast<size_t>(emitted_tris) * 3u);
            if (emitted_tris > 0u) {
                pending_calls_.back().vertex_count += emitted_tris * 3u;
                draw_count_ += emitted_tris;
            }
        }
        vqueue_[0]  = ring[r0];
        vqueue_[1]  = ring[r1];
        vqueue_[2]  = ring[r2];
        vqueue_len_ = qlen;
        const GsVertex& lv = ring[last_slot];
        cur_s_      = lv.s;
        cur_t_      = lv.t;
        cur_q_      = lv.q;
        cur_r_      = lv.r;
        cur_g_      = lv.g;
        cur_b_      = lv.b;
        cur_a_      = lv.a;
        cur_fog_    = fog_cur;
        stq_q       = q_bits;
    };

    if (ptype == GsPrimType::TRIANGLE_STRIP || ptype == GsPrimType::TRIANGLE_FAN || ptype == GsPrimType::TRIANGLE) {
        if (is_xyzf) run_tri_burst.template operator()<true>();
        else         run_tri_burst.template operator()<false>();
        return;
    }

    // Fallback for non-triangle primitives (SPRITE / LINE / POINT)
    GsSink::submit_packed_3reg_burst(ptr, vert_count, is_xyzf, stq_q);
}

void Gs::submit_packed_2reg_uv_xyz_burst(const uint8_t* ptr, size_t vert_count, bool is_xyzf) {
    if (vert_count == 0u) return;
    const uint64_t eff_prim = eff_prim_;
    const GsPrimType ptype = static_cast<GsPrimType>(eff_prim & 7u);
    if (ptype == GsPrimType::SPRITE && vqueue_len_ == 0u && (vert_count & 1u) == 0u) {
        const uint8_t ctx_idx = static_cast<uint8_t>((eff_prim >> 9) & 1u);
        const GsContext& c = ctx_[ctx_idx];
        const int32_t ofx = static_cast<int32_t>(c.xyoffset & 0xFFFFu);
        const int32_t ofy = static_cast<int32_t>((c.xyoffset >> 32) & 0xFFFFu);
        const float s_cur = cur_s_, t_cur = cur_t_, q_cur = cur_q_;
        const uint8_t r_cur = cur_r_, g_cur = cur_g_, b_cur = cur_b_, a_cur = cur_a_;
        uint8_t fog_cur = cur_fog_;
        uint16_t last_u = cur_u_, last_v = cur_v_;
        const size_t nsprites = vert_count >> 1;
        for (size_t s = 0; s < nsprites; ++s, ptr += 64u) {
            uint64_t uv0, p0_lo, p0_hi, uv1, p1_lo, p1_hi;
            std::memcpy(&uv0,   ptr +  0u, 8);
            std::memcpy(&p0_lo, ptr + 16u, 8);
            std::memcpy(&p0_hi, ptr + 24u, 8);
            std::memcpy(&uv1,   ptr + 32u, 8);
            std::memcpy(&p1_lo, ptr + 48u, 8);
            std::memcpy(&p1_hi, ptr + 56u, 8);

            GsVertex& va = vqueue_[0];
            va.ix = static_cast<int32_t>(p0_lo & 0xFFFFu) - ofx;
            va.iy = static_cast<int32_t>((p0_lo >> 32) & 0xFFFFu) - ofy;
            if (is_xyzf) {
                va.z   = static_cast<uint32_t>((p0_hi >> 4) & 0xFFFFFFu);
                va.fog = static_cast<uint8_t>((p0_hi >> 36) & 0xFFu);
                fog_cur = va.fog;
            } else {
                va.z   = static_cast<uint32_t>(p0_hi & 0xFFFFFFFFu);
                va.fog = fog_cur;
            }
            va.s = s_cur; va.t = t_cur; va.q = q_cur;
            va.u = static_cast<uint16_t>(uv0 & 0x3FFFu);
            va.v = static_cast<uint16_t>((uv0 >> 32) & 0x3FFFu);
            va.r = r_cur; va.g = g_cur; va.b = b_cur; va.a = a_cur;
            va.pad_[0] = 0; va.pad_[1] = 0; va.pad_[2] = 0;

            GsVertex& vb = vqueue_[1];
            vb.ix = static_cast<int32_t>(p1_lo & 0xFFFFu) - ofx;
            vb.iy = static_cast<int32_t>((p1_lo >> 32) & 0xFFFFu) - ofy;
            if (is_xyzf) {
                vb.z   = static_cast<uint32_t>((p1_hi >> 4) & 0xFFFFFFu);
                vb.fog = static_cast<uint8_t>((p1_hi >> 36) & 0xFFu);
                fog_cur = vb.fog;
            } else {
                vb.z   = static_cast<uint32_t>(p1_hi & 0xFFFFFFFFu);
                vb.fog = fog_cur;
            }
            vb.s = s_cur; vb.t = t_cur; vb.q = q_cur;
            last_u = static_cast<uint16_t>(uv1 & 0x3FFFu);
            last_v = static_cast<uint16_t>((uv1 >> 32) & 0x3FFFu);
            vb.u = last_u; vb.v = last_v;
            vb.r = r_cur; vb.g = g_cur; vb.b = b_cur; vb.a = a_cur;
            vb.pad_[0] = 0; vb.pad_[1] = 0; vb.pad_[2] = 0;

            vqueue_len_ = 2u;
            if (((p1_hi >> 47) & 1u) == 0u) {
                flush_primitive();
            }
            vqueue_len_ = 0u;
        }
        cur_u_ = last_u;
        cur_v_ = last_v;
        cur_fog_ = fog_cur;
        return;
    }
    GsSink::submit_packed_2reg_uv_xyz_burst(ptr, vert_count, is_xyzf);
}

void Gs::submit_packed_xyz(bool kick, bool has_fog, int32_t raw_x, int32_t raw_y, uint32_t z, uint8_t fog) {
    const uint64_t eff_prim = eff_prim_;
    const uint8_t ctx_idx = static_cast<uint8_t>((eff_prim >> 9) & 1u);
    const GsContext& c = ctx_[ctx_idx];
    const GsPrimType ptype = static_cast<GsPrimType>(eff_prim & 7u);
    const bool is_3d_tri = ((eff_prim & 0x100u) == 0u) &&
                           (ptype == GsPrimType::TRIANGLE ||
                            ptype == GsPrimType::TRIANGLE_STRIP ||
                            ptype == GsPrimType::TRIANGLE_FAN);

    const int32_t ofx = static_cast<int32_t>(c.xyoffset & 0xFFFFu);
    const int32_t ofy = static_cast<int32_t>((c.xyoffset >> 32) & 0xFFFFu);
    const uint32_t w0_u = static_cast<uint32_t>(raw_x);
    const uint32_t w1_u = static_cast<uint32_t>(raw_y);
    const bool out_of_16 = is_3d_tri && (((w0_u | w1_u) & 0xFFFF0000u) != 0u);

    GsVertex v;
    if (__builtin_expect(!out_of_16, 1)) {
        v.ix = static_cast<int32_t>(w0_u & 0xFFFFu) - ofx;
        v.iy = static_cast<int32_t>(w1_u & 0xFFFFu) - ofy;
        v.pad_[0] = 0u;
    } else {
        const int64_t ux = static_cast<int64_t>(raw_x) - static_cast<int64_t>(ofx);
        const int64_t uy = static_cast<int64_t>(raw_y) - static_cast<int64_t>(ofy);
        v.ix = static_cast<int32_t>(std::clamp<int64_t>(ux, -1073741824LL, 1073741824LL));
        v.iy = static_cast<int32_t>(std::clamp<int64_t>(uy, -1073741824LL, 1073741824LL));
        v.pad_[0] = 1u;
    }
    if (has_fog) {
        v.z   = z & 0xFFFFFFu;
        v.fog = fog;
        cur_fog_ = fog;
    } else {
        v.z   = z;
        v.fog = cur_fog_;
    }
    v.s = cur_s_;
    v.t = cur_t_;
    v.q = cur_q_;
    v.u = cur_u_;
    v.v = cur_v_;
    v.r = cur_r_;
    v.g = cur_g_;
    v.b = cur_b_;
    v.a = cur_a_;
    v.pad_[1] = 0; v.pad_[2] = 0;
    submit_vertex_decoded(kick, v);
}

void Gs::submit_vertex(bool kick, bool has_fog, uint64_t val) {
    const uint64_t eff_prim = eff_prim_;
    const uint8_t ctx_idx = static_cast<uint8_t>((eff_prim >> 9) & 1u);
    const GsContext& c = ctx_[ctx_idx];

    const int32_t raw_x = static_cast<int32_t>(val & 0xFFFFu);
    const int32_t raw_y = static_cast<int32_t>((val >> 16) & 0xFFFFu);
    const int32_t ofx   = static_cast<int32_t>(c.xyoffset & 0xFFFFu);
    const int32_t ofy   = static_cast<int32_t>((c.xyoffset >> 32) & 0xFFFFu);

    GsVertex v;
    v.ix = raw_x - ofx;
    v.iy = raw_y - ofy;
    if (has_fog) {
        v.z   = static_cast<uint32_t>((val >> 32) & 0xFFFFFFu);
        v.fog = static_cast<uint8_t>((val >> 56) & 0xFFu);
        cur_fog_ = v.fog;
    } else {
        v.z   = static_cast<uint32_t>(val >> 32);
        v.fog = cur_fog_;
    }
    v.s = cur_s_;
    v.t = cur_t_;
    v.q = cur_q_;
    v.u = cur_u_;
    v.v = cur_v_;
    v.r = cur_r_;
    v.g = cur_g_;
    v.b = cur_b_;
    v.a = cur_a_;
    v.pad_[0] = 0; v.pad_[1] = 0; v.pad_[2] = 0;
    submit_vertex_decoded(kick, v);
}

void Gs::submit_vertex_decoded(bool kick, const GsVertex& v) {
    const uint64_t eff_prim = eff_prim_;

    auto kick_tri_fast = [&]() noexcept {
        if (!pending_calls_.empty() && state_dirty_gen_ == last_call_gen_ &&
            last_norm_type_ == static_cast<uint8_t>(GsPrimType::TRIANGLE)) {
            if (pending_verts_.append(vqueue_, 3u)) {
                pending_calls_.back().vertex_count += 3u;
                ++draw_count_;
            }
            return;
        }
        flush_primitive();
    };

    const GsPrimType ptype = static_cast<GsPrimType>(eff_prim & 7u);
    switch (ptype) {
        case GsPrimType::TRIANGLE_STRIP:
            if (vqueue_len_ < 3) {
                vqueue_[vqueue_len_++] = v;
                if (vqueue_len_ == 3 && kick) kick_tri_fast();
            } else {
                vqueue_[0] = vqueue_[1];
                vqueue_[1] = vqueue_[2];
                vqueue_[2] = v;
                if (kick) kick_tri_fast();
            }
            break;

        case GsPrimType::SPRITE:
            vqueue_[vqueue_len_++] = v;
            if (vqueue_len_ >= 2) {
                if (kick) flush_primitive();
                vqueue_len_ = 0;
            }
            break;

        case GsPrimType::TRIANGLE:
            vqueue_[vqueue_len_++] = v;
            if (vqueue_len_ >= 3) {
                if (kick) kick_tri_fast();
                vqueue_len_ = 0;
            }
            break;

        case GsPrimType::TRIANGLE_FAN:
            if (vqueue_len_ < 3) {
                vqueue_[vqueue_len_++] = v;
                if (vqueue_len_ == 3 && kick) kick_tri_fast();
            } else {
                vqueue_[1] = vqueue_[2];
                vqueue_[2] = v;
                if (kick) kick_tri_fast();
            }
            break;

        case GsPrimType::POINT:
            vqueue_[0] = v;
            vqueue_len_ = 1;
            if (kick) flush_primitive();
            vqueue_len_ = 0;
            break;

        case GsPrimType::LINE:
            vqueue_[vqueue_len_++] = v;
            if (vqueue_len_ >= 2) {
                if (kick) flush_primitive();
                vqueue_len_ = 0;
            }
            break;

        case GsPrimType::LINE_STRIP:
            if (vqueue_len_ < 2) {
                vqueue_[vqueue_len_++] = v;
                if (vqueue_len_ == 2 && kick) flush_primitive();
            } else {
                vqueue_[0] = vqueue_[1];
                vqueue_[1] = v;
                if (kick) flush_primitive();
            }
            break;

        default:
            vqueue_len_ = 0;
            break;
    }
}

void Gs::flush_primitive() {
    const uint64_t eff_prim = eff_prim_;
    const GsPrimType ptype = static_cast<GsPrimType>(eff_prim & 7u);

    // Ultra-fast dirty-gen coalescing for 3D triangles/strips/fans/lines/points:
    // ZERO 128B GsDrawCall construction, ZERO memcmp, and ZERO vector zero-fill!
    if (ptype != GsPrimType::SPRITE) {
        uint8_t norm_t = static_cast<uint8_t>(ptype);
        uint32_t emit_n = 3u;
        if (ptype == GsPrimType::TRIANGLE_STRIP || ptype == GsPrimType::TRIANGLE_FAN) {
            norm_t = static_cast<uint8_t>(GsPrimType::TRIANGLE);
        } else if (ptype == GsPrimType::LINE || ptype == GsPrimType::LINE_STRIP) {
            norm_t = static_cast<uint8_t>(GsPrimType::LINE);
            emit_n = 2u;
        } else if (ptype == GsPrimType::POINT) {
            emit_n = 1u;
        } else if (ptype != GsPrimType::TRIANGLE) {
            return;
        }
        if (!pending_calls_.empty() && state_dirty_gen_ == last_call_gen_ && norm_t == last_norm_type_) {
            if (pending_verts_.append(vqueue_, emit_n)) {
                pending_calls_.back().vertex_count += emit_n;
                ++draw_count_;
            }
            return;
        }
    }

    const uint8_t ctx_idx = static_cast<uint8_t>((eff_prim >> 9) & 1u);
    const GsContext& c = ctx_[ctx_idx];

    // ========================================================================
    // COD3 In-Place VQ / Codebook Texture Expansion Fast-Path (PS2 GS Texture
    // Cache Accurate!):
    //   COD3 decompresses every 64x64..512x256 texture in VRAM via vu1pc 3350:
    //   16 reverse-ordered 8x8 PSMCT32 sprites (fbw=32, FST=1, TME=1, DECAL,
    //   ABE=0, ATE=0, ZMSK=1) reading a 32x32 PSMT8/T4 codebook index texture
    //   into the SAME VRAM blocks with NO intervening TEXFLUSH.
    //   By snapshotting the source texture ONCE per (texflush_epoch, TEX0) and
    //   expanding directly into vram_ using the cached CLUT, we:
    //     (1) eliminate the self-overwrite corruption of blocks 0..5 (profile
    //         keyboard glow ring, backspace/enter icons, 143 Saint-Lo textures!),
    //     (2) keep vram_ immediately coherent for MetalRenderer's HW MTLTexture
    //         cache with ZERO GPU->CPU readback stalls!
    // ========================================================================
    if (ptype == GsPrimType::SPRITE) {
        GsExtras& ex = *extras_;
        if (ex.vq_cache_gen != state_dirty_gen_) {
            const bool tme  = (eff_prim & 0x10u) != 0;
            const bool abe  = (eff_prim & 0x40u) != 0;
            const bool fst  = (eff_prim & 0x100u) != 0;
            const uint32_t fbw   = static_cast<uint32_t>((c.frame >> 16) & 0x3Fu);
            const GsPsm fpsm     = static_cast<GsPsm>((c.frame >> 24) & 0x3Fu);
            const uint32_t fbmsk = static_cast<uint32_t>(c.frame >> 32);
            const bool zmsk      = ((c.zbuf >> 32) & 1u) != 0;
            const bool ate       = (c.test & 1u) != 0;
            const bool date      = ((c.test >> 14) & 1u) != 0;
            const bool zte       = ((c.test >> 16) & 1u) != 0;
            const uint32_t ztst  = static_cast<uint32_t>((c.test >> 17) & 3u);
            const GsPsm tpsm     = static_cast<GsPsm>((c.tex0 >> 20) & 0x3Fu);
            const uint32_t tfx   = static_cast<uint32_t>((c.tex0 >> 35) & 3u);
            const uint32_t wms   = static_cast<uint32_t>(c.clamp & 3u);
            const uint32_t wmt   = static_cast<uint32_t>((c.clamp >> 2) & 3u);
            const uint32_t mxl   = static_cast<uint32_t>((c.tex1 >> 2) & 7u);
            ex.vq_eligible = tme && fst && !abe && !ate && !date && zmsk && (!zte || ztst == 1u) &&
                             fpsm == GsPsm::PSMCT32 && fbw == 32u && fbmsk == 0u &&
                             tfx == 1u && (tpsm == GsPsm::PSMT8 || tpsm == GsPsm::PSMT4) &&
                             wms == 0u && wmt == 0u && mxl == 0u;
            if (ex.vq_eligible) {
                ex.vq_fbp  = static_cast<uint32_t>(c.frame & 0x1FFu);
                ex.vq_tbp  = static_cast<uint32_t>(c.tex0 & 0x3FFFu);
                ex.vq_tbw  = static_cast<uint32_t>((c.tex0 >> 14) & 0x3Fu);
                ex.vq_tpsm = tpsm;
                ex.vq_tw   = std::min<uint32_t>(static_cast<uint32_t>((c.tex0 >> 26) & 0xFu), 10u);
                ex.vq_th   = std::min<uint32_t>(static_cast<uint32_t>((c.tex0 >> 30) & 0xFu), 10u);
                const uint32_t cpsm_raw = static_cast<uint32_t>((c.tex0 >> 51) & 0xFu);
                ex.vq_cpsm = (cpsm_raw == 0u) ? GsPsm::PSMCT32 : static_cast<GsPsm>(cpsm_raw);
                ex.vq_csa  = static_cast<uint32_t>((c.tex0 >> 56) & 0x1Fu);
                ex.vq_scx0 = static_cast<int32_t>(c.scissor & 0x7FFu);
                ex.vq_scx1 = static_cast<int32_t>((c.scissor >> 16) & 0x7FFu);
                ex.vq_scy0 = static_cast<int32_t>((c.scissor >> 32) & 0x7FFu);
                ex.vq_scy1 = static_cast<int32_t>((c.scissor >> 48) & 0x7FFu);
            }
            ex.vq_cache_gen = state_dirty_gen_;
        }

        if (ex.vq_eligible) {
            const GsVertex& v0 = vqueue_[0];
            const GsVertex& v1 = vqueue_[1];
            const int32_t x0 = v0.ix >> 4;
            const int32_t y0 = v0.iy >> 4;
            const int32_t x1 = v1.ix >> 4;
            const int32_t y1 = v1.iy >> 4;
            const int32_t dx = x1 - x0;
            const int32_t dy = y1 - y0;
            const int32_t u0 = static_cast<int32_t>(v0.u) >> 4;
            const int32_t v0_t = static_cast<int32_t>(v0.v) >> 4;
            const int32_t du = (static_cast<int32_t>(v1.u) >> 4) - u0;
            const int32_t dv = (static_cast<int32_t>(v1.v) >> 4) - v0_t;

            // Exact 1:1 VRAM codebook/reinterpretation expansion sprite
            if (dx > 0 && dy > 0 && dx == du && dy == dv && dx <= 64 && dy <= 64 &&
                x0 >= 0 && y0 >= 0 && x1 <= 2048 && y1 <= 2048) {
                if (!pending_calls_.empty()) flush_draws();

                const uint32_t fbp  = ex.vq_fbp;
                const uint32_t fbw  = 32u;
                const GsPsm tpsm    = ex.vq_tpsm;
                const uint32_t tbp  = ex.vq_tbp;
                const uint32_t tbw  = ex.vq_tbw;
                const uint32_t tw   = ex.vq_tw;
                const uint32_t th   = ex.vq_th;
                const uint32_t tex_w = 1u << tw;
                const uint32_t tex_h = 1u << th;
                const uint32_t wmask = tex_w - 1u;
                const uint32_t hmask = tex_h - 1u;
                const GsPsm cpsm    = ex.vq_cpsm;
                const uint32_t csa  = ex.vq_csa;
                const bool is_16bit_clut = (cpsm == GsPsm::PSMCT16 || cpsm == GsPsm::PSMCT16S);
                const auto* clut16 = reinterpret_cast<const uint16_t*>(clut_);

                // Capture immutable pre-write texture snapshot for this TEXFLUSH epoch (zero-malloc 16-slot pool!)
                const SwizzleTables& lut = swizzle_lut();
                const uint8_t* snap_ptr = nullptr;
                uint64_t snap_hash = 0;
                if (__builtin_expect(ex.last_snap_ptr != nullptr && ex.vq_snap_gen == state_dirty_gen_, 1)) {
                    snap_ptr  = ex.last_snap_ptr;
                    snap_hash = ex.last_snap_hash;
                } else {
                    const TexSnapKey key{texflush_epoch_, tbp, static_cast<uint16_t>(tbw),
                                         static_cast<uint8_t>(tpsm), static_cast<uint8_t>(tw), static_cast<uint8_t>(th)};
                    if (ex.last_snap_ptr && ex.last_snap_key == key) {
                        snap_ptr  = ex.last_snap_ptr;
                        snap_hash = ex.last_snap_hash;
                        ex.vq_snap_gen = state_dirty_gen_;
                    } else {
                        for (uint32_t si = 0; si < ex.snap_count; ++si) {
                            if (ex.snap_pool[si].valid && ex.snap_pool[si].key == key) {
                                snap_ptr  = ex.snap_pool[si].data;
                                snap_hash = ex.snap_pool[si].content_hash;
                                break;
                            }
                        }
                        if (!snap_ptr) {
                            uint32_t slot_idx;
                            if (ex.snap_count < GsExtras::kMaxSnapSlots) {
                                slot_idx = ex.snap_count++;
                            } else {
                                slot_idx = ex.snap_next_evict;
                                ex.snap_next_evict = (ex.snap_next_evict + 1u) % GsExtras::kMaxSnapSlots;
                            }
                            SnapSlot& sl = ex.snap_pool[slot_idx];
                            const size_t snap_bytes = static_cast<size_t>(tex_w) * tex_h;
                            uint8_t* sbuf = sl.ensure(snap_bytes);
                            if (!sbuf) return;
                            const uint32_t sbase = tbp * 256u;
                            if (tpsm == GsPsm::PSMT8) {
                                const uint32_t spr = pages_per_row(tbw, 128u);
                                for (uint32_t sy = 0; sy < tex_h; ++sy) {
                                    const uint32_t py_off = (sy >> 6) * spr;
                                    const uint16_t* rlut = lut.t8[sy & 63u];
                                    uint8_t* drow = sbuf + static_cast<size_t>(sy) * tex_w;
                                    for (uint32_t sx = 0; sx < tex_w; ++sx) {
                                        drow[sx] = vram_[(sbase + ((sx >> 7) + py_off) * GS_PAGE_SIZE + rlut[sx & 127u]) & GS_VRAM_MASK];
                                    }
                                }
                            } else {
                                const uint32_t spr = pages_per_row(tbw, 128u);
                                for (uint32_t sy = 0; sy < tex_h; ++sy) {
                                    const uint32_t py_off = (sy >> 7) * spr;
                                    const uint16_t* rlut = lut.t4_nibble[sy & 127u];
                                    uint8_t* drow = sbuf + static_cast<size_t>(sy) * tex_w;
                                    for (uint32_t sx = 0; sx < tex_w; ++sx) {
                                        const uint32_t nib = rlut[sx & 127u];
                                        const uint32_t sa = (sbase + ((sx >> 7) + py_off) * GS_PAGE_SIZE + (nib >> 1)) & GS_VRAM_MASK;
                                        drow[sx] = static_cast<uint8_t>((vram_[sa] >> ((nib & 1u) << 2)) & 0x0Fu);
                                    }
                                }
                            }
                            sl.key = key;
                            sl.content_hash = gs_hash_bytes(sbuf, snap_bytes);
                            sl.valid = true;
                            snap_ptr  = sbuf;
                            snap_hash = sl.content_hash;
                        }
                        ex.last_snap_key  = key;
                        ex.last_snap_ptr  = snap_ptr;
                        ex.last_snap_hash = snap_hash;
                        ex.vq_snap_gen    = state_dirty_gen_;
                    }
                }
                const uint8_t* src_idx = snap_ptr;

                // Scissor clip (cached from state_dirty_gen_)
                const int32_t cx0 = std::max(x0, ex.vq_scx0);
                const int32_t cy0 = std::max(y0, ex.vq_scy0);
                const int32_t cx1 = std::min(x1 - 1, ex.vq_scx1);
                const int32_t cy1 = std::min(y1 - 1, ex.vq_scy1);

                const uint32_t pr = pages_per_row(fbw, 64u);
                const uint32_t dst_base = (fbp * 32u) * 256u;

                // Ultra-fast 8x8 PSMT8 -> PSMCT32 path (100% of COD3 vu1pc 3350's 10,240/frame sprites!):
                //   1) 4,096-slot direct-mapped memo table skips unchanged re-streamed 8x8 blocks in O(1)!
                //   2) ARM64 NEON 128-bit contiguous 64B-column row-diff eliminates LUT reads & scattered stores!
                //   3) Only bumps page_gen_[] when pixels ACTUALLY changed!
                if (dx == 8 && dy == 8 && cx0 == x0 && cy0 == y0 && cx1 == x0 + 7 && cy1 == y0 + 7 &&
                    (x0 & 63) <= 56 && (y0 & 31) <= 24 &&
                    tpsm == GsPsm::PSMT8 && !is_16bit_clut && cpsm != GsPsm::PSMCT24) {
                    const uint32_t pg_base = (dst_base + ((static_cast<uint32_t>(x0) >> 6) +
                                              (static_cast<uint32_t>(y0) >> 5) * pr) * GS_PAGE_SIZE) & GS_VRAM_MASK;
                    if (pg_base + GS_PAGE_SIZE <= GS_VRAM_SIZE) {
                        const uint32_t pg = (pg_base >> 13) & (GS_NUM_PAGES - 1u);
                        const uint32_t x_in_pg = static_cast<uint32_t>(x0) & 63u;
                        const uint32_t y_in_pg = static_cast<uint32_t>(y0) & 31u;
                        const uint32_t su0 = static_cast<uint32_t>(u0) & wmask;
                        const uint32_t sv0 = static_cast<uint32_t>(v0_t) & hmask;
                        const bool linear_u = (su0 + 8u <= tex_w);
                        const bool block_aligned = ((x_in_pg & 7u) == 0u) && ((y_in_pg & 7u) == 0u);

                        uint64_t vq_clut_h = 0;
                        uint32_t dst_key = 0;
                        uint32_t src_uv_wh = 0;
                        uint32_t cur_ext_gen = ex.vq_ext_gen[pg];
                        VqMemoEntry* memo_slot = nullptr;
                        if (block_aligned) {
                            if (ex.cached_vq_clut_gen != clut_gen_) {
                                ex.cached_vq_clut_hash = gs_hash_bytes(clut_, sizeof(clut_));
                                ex.cached_vq_clut_gen  = clut_gen_;
                            }
                            vq_clut_h = ex.cached_vq_clut_hash;
                            dst_key   = (pg << 11) | (y_in_pg << 6) | x_in_pg;
                            src_uv_wh = (su0 & 0x3FFu) | ((sv0 & 0x3FFu) << 10) | ((tw & 0xFu) << 20) | ((th & 0xFu) << 24);
                            const uint32_t midx = ((dst_key * 2654435761u) >> 20) & (GsExtras::kVqMemoSize - 1u);
                            memo_slot = &ex.vq_memo[midx];
                            if (memo_slot->dst_key == dst_key &&
                                memo_slot->ext_gen == cur_ext_gen &&
                                memo_slot->src_uv_wh == src_uv_wh &&
                                memo_slot->snap_hash == snap_hash &&
                                memo_slot->clut_hash == vq_clut_h) {
                                // Still record touched page for GPU RT invalidation (does NOT bump page_gen_!)
                                ex.vq_dirty_mask[pg >> 6] |= (1ULL << (pg & 63u));
                                ex.vq_dirty_any = true;
                                ++draw_count_;
                                return;
                            }
                        }

                        uint8_t* vp = vram_ + pg_base;
                        const uint32_t* pal = clut_;
                        uint64_t diff64 = 0;
                        static_assert(__BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__, "ARM64 little-endian required");
#if defined(__aarch64__)
                        if (block_aligned && linear_u) {
                            // One entire 8x8 tile is ONE contiguous 256-byte GS block (4 x 64B columns)!
                            // Row pair (2k, 2k+1) packs into 4 sequential 128-bit NEON vectors with ZERO LUT reads!
                            uint8_t* blk_ptr = vp + static_cast<uint32_t>(kBlockCT32[y_in_pg >> 3][x_in_pg >> 3]) * 256u;
                            uint32x4_t diff_v = vdupq_n_u32(0);
                            for (int32_t k = 0; k < 4; ++k) {
                                const uint8_t* sp0 = src_idx + static_cast<size_t>((v0_t + k * 2) & hmask) * tex_w + su0;
                                const uint8_t* sp1 = src_idx + static_cast<size_t>((v0_t + k * 2 + 1) & hmask) * tex_w + su0;
                                uint32_t* cp = reinterpret_cast<uint32_t*>(blk_ptr + static_cast<uint32_t>(k) * 64u);
                                const uint32x4_t o0 = vld1q_u32(cp + 0);
                                const uint32x4_t o1 = vld1q_u32(cp + 4);
                                const uint32x4_t o2 = vld1q_u32(cp + 8);
                                const uint32x4_t o3 = vld1q_u32(cp + 12);
                                const uint32_t a0[4] = {pal[sp0[0]], pal[sp0[1]], pal[sp1[0]], pal[sp1[1]]};
                                const uint32_t a1[4] = {pal[sp0[2]], pal[sp0[3]], pal[sp1[2]], pal[sp1[3]]};
                                const uint32_t a2[4] = {pal[sp0[4]], pal[sp0[5]], pal[sp1[4]], pal[sp1[5]]};
                                const uint32_t a3[4] = {pal[sp0[6]], pal[sp0[7]], pal[sp1[6]], pal[sp1[7]]};
                                const uint32x4_t n0 = vld1q_u32(a0);
                                const uint32x4_t n1 = vld1q_u32(a1);
                                const uint32x4_t n2 = vld1q_u32(a2);
                                const uint32x4_t n3 = vld1q_u32(a3);
                                diff_v = vorrq_u32(diff_v, vorrq_u32(vorrq_u32(veorq_u32(o0, n0), veorq_u32(o1, n1)),
                                                                     vorrq_u32(veorq_u32(o2, n2), veorq_u32(o3, n3))));
                                vst1q_u32(cp + 0,  n0);
                                vst1q_u32(cp + 4,  n1);
                                vst1q_u32(cp + 8,  n2);
                                vst1q_u32(cp + 12, n3);
                            }
                            diff64 = static_cast<uint64_t>(vmaxvq_u32(diff_v));
                        } else
#endif
                        if (linear_u && (x_in_pg & 1u) == 0u) {
                            // 64-bit paired kCol32 writes: 4 loads/XORs/stores per 8px row!
                            for (int32_t r = 0; r < 8; ++r) {
                                const uint8_t* sp = src_idx + static_cast<size_t>((v0_t + r) & hmask) * tex_w + su0;
                                const uint16_t* rl = lut.ct32[(y0 + r) & 31] + x_in_pg;
                                const uint32_t d0 = rl[0], d1 = rl[2], d2 = rl[4], d3 = rl[6];
                                const uint64_t p0 = static_cast<uint64_t>(pal[sp[0]]) | (static_cast<uint64_t>(pal[sp[1]]) << 32);
                                const uint64_t p1 = static_cast<uint64_t>(pal[sp[2]]) | (static_cast<uint64_t>(pal[sp[3]]) << 32);
                                const uint64_t p2 = static_cast<uint64_t>(pal[sp[4]]) | (static_cast<uint64_t>(pal[sp[5]]) << 32);
                                const uint64_t p3 = static_cast<uint64_t>(pal[sp[6]]) | (static_cast<uint64_t>(pal[sp[7]]) << 32);
                                uint64_t o0, o1, o2, o3;
                                std::memcpy(&o0, vp + d0, 8);
                                std::memcpy(&o1, vp + d1, 8);
                                std::memcpy(&o2, vp + d2, 8);
                                std::memcpy(&o3, vp + d3, 8);
                                diff64 |= (o0 ^ p0) | (o1 ^ p1) | (o2 ^ p2) | (o3 ^ p3);
                                std::memcpy(vp + d0, &p0, 8);
                                std::memcpy(vp + d1, &p1, 8);
                                std::memcpy(vp + d2, &p2, 8);
                                std::memcpy(vp + d3, &p3, 8);
                            }
                        } else {
                            for (int32_t r = 0; r < 8; ++r) {
                                const uint8_t* srow = src_idx + static_cast<size_t>((v0_t + r) & hmask) * tex_w;
                                const uint16_t* rl = lut.ct32[(y0 + r) & 31] + x_in_pg;
                                for (uint32_t k = 0; k < 8u; ++k) {
                                    const uint32_t col = pal[srow[(su0 + k) & wmask]];
                                    const uint32_t off = rl[k];
                                    uint32_t oldv;
                                    std::memcpy(&oldv, vp + off, 4);
                                    diff64 |= static_cast<uint64_t>(oldv ^ col);
                                    std::memcpy(vp + off, &col, 4);
                                }
                            }
                        }
                        if (diff64 != 0ULL) {
                            ++page_gen_[pg];
                            ++vram_gen_;
                            if (!block_aligned) ++ex.vq_ext_gen[pg];
                        }
                        // Always notify GPU RT invalidation on VQ write even when bytes match prior VRAM!
                        ex.vq_dirty_mask[pg >> 6] |= (1ULL << (pg & 63u));
                        ex.vq_dirty_any = true;
                        if (memo_slot) {
                            memo_slot->snap_hash = snap_hash;
                            memo_slot->clut_hash = vq_clut_h;
                            memo_slot->dst_key   = dst_key;
                            memo_slot->src_uv_wh = src_uv_wh;
                            memo_slot->ext_gen   = cur_ext_gen;
                        }
                        ++draw_count_;
                        return;
                    }
                }

                uint32_t last_pg = 0xFFFFFFFFu;
                for (int32_t py = cy0; py <= cy1; ++py) {
                    const uint32_t sv = static_cast<uint32_t>(v0_t + (py - y0)) & hmask;
                    const uint8_t* src_row = src_idx + static_cast<size_t>(sv) * tex_w;
                    const uint32_t page_row = (static_cast<uint32_t>(py) >> 5) * pr;
                    const uint16_t* row_lut = lut.ct32[py & 31];
                    for (int32_t px = cx0; px <= cx1; ++px) {
                        const uint32_t su = static_cast<uint32_t>(u0 + (px - x0)) & wmask;
                        const uint8_t idx = src_row[su];
                        uint32_t color;
                        if (is_16bit_clut) {
                            const uint32_t slot = (tpsm == GsPsm::PSMT8)
                                ? (((csa & 16u) ? 256u : 0u) + idx)
                                : ((csa * 16u + (idx & 15u)) & 511u);
                            color = expand_rgba16(clut16[slot], texa_);
                        } else {
                            const uint32_t slot = (tpsm == GsPsm::PSMT8)
                                ? idx
                                : (((csa & 15u) * 16u + (idx & 15u)) & 255u);
                            color = (cpsm == GsPsm::PSMCT24) ? expand_rgba24(clut_[slot], texa_) : clut_[slot];
                        }
                        const uint32_t addr = (dst_base + ((static_cast<uint32_t>(px) >> 6) + page_row) * GS_PAGE_SIZE +
                                               row_lut[px & 63]) & GS_VRAM_MASK;
                        uint32_t oldv;
                        std::memcpy(&oldv, vram_ + addr, 4);
                        if (oldv != color) {
                            std::memcpy(vram_ + addr, &color, 4);
                            const uint32_t pg = (addr >> 13) & (GS_NUM_PAGES - 1u);
                            if (pg != last_pg) {
                                ++page_gen_[pg];
                                ++vram_gen_;
                                ++ex.vq_ext_gen[pg];
                                ex.vq_dirty_mask[pg >> 6] |= (1ULL << (pg & 63u));
                                ex.vq_dirty_any = true;
                                last_pg = pg;
                            }
                        }
                    }
                }

                ++draw_count_;
                return;
            }
        }
    }

    // Standard hardware-rendered draw call: flatten into pending_calls_ / pending_verts_
    uint64_t norm_type = eff_prim & 7u;
    if (ptype == GsPrimType::TRIANGLE_STRIP || ptype == GsPrimType::TRIANGLE_FAN) {
        norm_type = static_cast<uint64_t>(GsPrimType::TRIANGLE);
    } else if (ptype == GsPrimType::LINE_STRIP) {
        norm_type = static_cast<uint64_t>(GsPrimType::LINE);
    }
    uint32_t emit_count = 0;
    switch (ptype) {
        case GsPrimType::POINT: emit_count = 1; break;
        case GsPrimType::LINE:
        case GsPrimType::LINE_STRIP:
        case GsPrimType::SPRITE: emit_count = 2; break;
        case GsPrimType::TRIANGLE:
        case GsPrimType::TRIANGLE_STRIP:
        case GsPrimType::TRIANGLE_FAN: emit_count = 3; break;
        default: return;
    }

    if (!pending_calls_.empty() && state_dirty_gen_ == last_call_gen_ &&
        static_cast<uint8_t>(norm_type) == last_norm_type_) {
        if (pending_verts_.append(vqueue_, emit_count)) {
            pending_calls_.back().vertex_count += emit_count;
            ++draw_count_;
        }
        return;
    }

    // Lazily snapshot active 2 KiB CLUT into 256-slot ClutSnap ring for indexed draws
    // (eliminates premature Gs::load_clut -> flush_draws() storms! Flushes only if all 256 slots fill.)
    GsExtras& ex_dc = *extras_;
    uint16_t snap_id = 0xFFFFu;
    bool is_indexed_draw = false;
    if ((eff_prim & 0x10u) != 0u) {
        const GsPsm tpsm = static_cast<GsPsm>((c.tex0 >> 20) & 0x3Fu);
        if (tpsm == GsPsm::PSMT8 || tpsm == GsPsm::PSMT4 ||
            tpsm == GsPsm::PSMT8H || tpsm == GsPsm::PSMT4HL || tpsm == GsPsm::PSMT4HH) {
            is_indexed_draw = true;
            if (ex_dc.cur_clut_snap_id == 0xFFFFu || ex_dc.cur_clut_snap_gen != clut_gen_) {
                if (ex_dc.clut_snap_count >= GsExtras::kMaxClutSnaps) {
                    flush_draws();
                }
                const uint16_t sid = static_cast<uint16_t>(ex_dc.clut_snap_count++);
                std::memcpy(ex_dc.clut_snaps[sid], clut_, sizeof(clut_));
                ex_dc.clut_snap_gens[sid] = clut_gen_;
                ex_dc.cur_clut_snap_id    = sid;
                ex_dc.cur_clut_snap_gen   = clut_gen_;
            }
            snap_id = ex_dc.cur_clut_snap_id;
        }
    }

    const uint32_t first_vert = static_cast<uint32_t>(pending_verts_.size());
    if (!pending_verts_.append(vqueue_, emit_count)) return;

    GsDrawCall dc{};
    dc.prim           = (eff_prim & ~7ULL) | norm_type;
    dc.ctx            = c;
    dc.texa           = texa_;
    dc.fogcol         = fogcol_;
    dc.texclut        = texclut_;
    dc.scanmsk        = scanmsk_;
    dc.dimx           = dimx_;
    dc.texflush_epoch = texflush_epoch_;
    dc.ctx_idx        = ctx_idx;
    dc.dthe           = static_cast<uint8_t>(dthe_ & 1u);
    dc.colclamp       = static_cast<uint8_t>(colclamp_ & 1u);
    dc.pabe           = static_cast<uint8_t>(pabe_ & 1u);
    dc.clut_snap_id   = snap_id;

    if (!pending_calls_.empty() && draw_state_equal(pending_calls_.back(), dc)) {
        pending_calls_.back().vertex_count += emit_count;
    } else {
        dc.first_vertex = first_vert;
        dc.vertex_count = emit_count;
        pending_calls_.push_back(dc);
        if (is_indexed_draw) ex_dc.pending_has_indexed = true;
    }
    last_call_gen_  = state_dirty_gen_;
    last_norm_type_ = static_cast<uint8_t>(norm_type);
    ++draw_count_;
}

void Gs::flush_draws() {
    GsExtras& ex = *extras_;
    if (ex.vq_dirty_any) {
        if (renderer_) {
            // Emit exact contiguous page runs so VQ scratch writes never spuriously invalidate
            // an unrelated display RT sitting between two distant VQ scratch regions!
            uint32_t run_start = GS_NUM_PAGES;
            uint32_t run_end   = 0;
            for (uint32_t wi = 0; wi < 8u; ++wi) {
                uint64_t m = ex.vq_dirty_mask[wi];
                ex.vq_dirty_mask[wi] = 0ULL;
                while (m != 0ULL) {
                    const uint32_t bit = static_cast<uint32_t>(__builtin_ctzll(m));
                    const uint32_t pg  = (wi << 6) | bit;
                    if (run_start == GS_NUM_PAGES) {
                        run_start = pg;
                        run_end   = pg + 1u;
                    } else if (pg == run_end) {
                        ++run_end;
                    } else {
                        renderer_->on_vram_write(run_start << 13, (run_end - run_start) << 13, texflush_epoch_);
                        run_start = pg;
                        run_end   = pg + 1u;
                    }
                    m &= (m - 1ULL);
                }
            }
            if (run_start < GS_NUM_PAGES) {
                renderer_->on_vram_write(run_start << 13, (run_end - run_start) << 13, texflush_epoch_);
            }
        } else {
            std::memset(ex.vq_dirty_mask, 0, sizeof(ex.vq_dirty_mask));
        }
        ex.vq_dirty_any = false;
    }
    if (pending_calls_.empty()) return;
    if (renderer_) {
        ex.in_flush_draws = true;
        renderer_->submit_draws(*this, pending_calls_.data(), pending_calls_.size(),
                                pending_verts_.data(), pending_verts_.size());
        ex.in_flush_draws = false;
    }
    pending_calls_.clear();
    pending_verts_.clear();
    ex.pending_has_indexed = false;
    ex.clut_snap_count = 0;
    ex.cur_clut_snap_id = 0xFFFFu;
    ex.cur_clut_snap_gen = 0;
}

// ============================================================================
// Privileged Registers, IRQs, Display Info, VBlank
// ============================================================================

void Gs::signal_irq(GsIrqEvent ev, uint32_t csr_bit, uint32_t imr_bit) {
    csr_ |= csr_bit;
    if ((imr_ & imr_bit) == 0u && on_irq) {
        on_irq(ev, csr_bit);
    }
}

GsDisplayInfo Gs::current_display_info() const noexcept {
    GsDisplayInfo info{};
    info.pmode      = pmode_;
    info.smode2     = smode2_;
    info.dispfb1    = dispfb1_;
    info.display1   = display1_;
    info.dispfb2    = dispfb2_;
    info.display2   = display2_;
    info.bgcolor    = bgcolor_;
    info.interlaced = (smode2_ & 1u) != 0u;
    info.odd_field  = odd_field_;
    info.frame_index = frame_index_;

    const bool en1 = (pmode_ & 1u) != 0u;
    const bool en2 = (pmode_ & 2u) != 0u;
    bool use_c1 = false;
    if (en1 && en2) {
        // Both circuits active (e.g. PS2 anti-flicker merge PMODE=0x8067 with
        // DISPFB1 dby=0 / DISPLAY1 512x448 and DISPFB2 dby=1 / DISPLAY2 512x447):
        // prefer circuit 1 so full height displays with zero 1-line vertical shift.
        use_c1 = (display1_ != 0u) || ((dispfb1_ & 0x1FFu) == (dispfb2_ & 0x1FFu));
    } else if (en1) {
        use_c1 = true;
    } else if (en2) {
        use_c1 = false;
    } else {
        use_c1 = (display1_ != 0u || dispfb1_ != 0u) || (display2_ == 0u && dispfb2_ == 0u);
    }
    const uint64_t fb  = use_c1 ? dispfb1_ : dispfb2_;
    const uint64_t dsp = use_c1 ? display1_ : display2_;

    info.fbp = static_cast<uint32_t>(fb & 0x1FFu);
    info.fbw = static_cast<uint32_t>((fb >> 9) & 0x3Fu);
    info.psm = static_cast<GsPsm>((fb >> 15) & 0x1Fu);

    const uint32_t magh = static_cast<uint32_t>((dsp >> 23) & 0xFu) + 1u;
    const uint32_t magv = static_cast<uint32_t>((dsp >> 27) & 0x3u) + 1u;
    const uint32_t dw   = static_cast<uint32_t>((dsp >> 32) & 0xFFFu) + 1u;
    const uint32_t dh   = static_cast<uint32_t>((dsp >> 44) & 0x7FFu) + 1u;

    // PS2 GS SMODE2: bit0=INT (interlace), bit1=FFMD:
    //   INT=1, FFMD=0 (FIELD): alternating lines of a full-height (448-line) framebuffer -> do NOT halve!
    //   INT=1, FFMD=1 (FRAME): both fields scan the same half-height (224-line) framebuffer -> halve h!
    const bool frame_mode_half_h = ((smode2_ & 3u) == 3u);
    uint32_t w = (dsp != 0) ? (dw / magh) : 640u;
    uint32_t h = (dsp != 0) ? (dh / magv) : 448u;
    if (dsp != 0 && frame_mode_half_h && h > 256u) {
        h /= 2u;
    }
    if (w < 64u || w > 2048u) w = info.fbw ? (info.fbw * 64u) : 640u;
    if (h < 64u || h > 2048u) h = frame_mode_half_h ? 224u : 448u;
    info.width = w;
    info.height = h;
    return info;
}

void Gs::write_priv(uint32_t addr, uint64_t val) {
    const uint32_t off = addr & 0x1FF0u;
    switch (off) {
        case GsPriv::PMODE:    pmode_ = val; break;
        case GsPriv::SMODE1:   smode1_ = val; break;
        case GsPriv::SMODE2:   smode2_ = val; break;
        case GsPriv::SRFSH:    srfsh_ = val; break;
        case GsPriv::SYNCH1:   synch1_ = val; break;
        case GsPriv::SYNCH2:   synch2_ = val; break;
        case GsPriv::SYNCV:    syncv_ = val; break;
        case GsPriv::DISPFB1: {
            const bool changed = (val != dispfb1_);
            dispfb1_ = val;
            if (changed) {
                flush_draws();
            }
            break;
        }
        case GsPriv::DISPLAY1: display1_ = val; break;
        case GsPriv::DISPFB2: {
            const bool changed = (val != dispfb2_);
            dispfb2_ = val;
            if (changed) {
                flush_draws();
            }
            break;
        }
        case GsPriv::DISPLAY2: display2_ = val; break;
        case GsPriv::EXTBUF:   extbuf_ = val; break;
        case GsPriv::EXTDATA:  extdata_ = val; break;
        case GsPriv::EXTWRITE: extwrite_ = val; break;
        case GsPriv::BGCOLOR:  bgcolor_ = val & 0xFFFFFFu; break;
        case GsPriv::CSR:
            // Bits 0..4 are write-1-to-clear interrupt status bits
            csr_ &= ~(val & 0x1Fu);
            if (val & (1u << 8)) {
                flush_draws();
            }
            if (val & (1u << 9)) {
                // Soft GS reset preserves VRAM contents per PS2 hardware behavior
                vqueue_len_ = 0;
                pending_calls_.clear();
                pending_verts_.clear();
                extras_->pending_has_indexed = false;
                trxdir_ = 3u;
                csr_ &= ~0x1Fu;
                imr_ = 0xFF00u;
            }
            break;
        case GsPriv::IMR:
            imr_ = val & 0xFF00u;
            break;
        case GsPriv::BUSDIR:
            busdir_ = val & 1u;
            break;
        case GsPriv::SIGLBLID:
            siglblid_ = val;
            break;
        default:
            break;
    }
}

uint64_t Gs::read_priv(uint32_t addr) {
    const uint32_t off = addr & 0x1FF0u;
    switch (off) {
        case GsPriv::PMODE:    return pmode_;
        case GsPriv::SMODE1:   return smode1_;
        case GsPriv::SMODE2:   return smode2_;
        case GsPriv::SRFSH:    return srfsh_;
        case GsPriv::SYNCH1:   return synch1_;
        case GsPriv::SYNCH2:   return synch2_;
        case GsPriv::SYNCV:    return syncv_;
        case GsPriv::DISPFB1:  return dispfb1_;
        case GsPriv::DISPLAY1: return display1_;
        case GsPriv::DISPFB2:  return dispfb2_;
        case GsPriv::DISPLAY2: return display2_;
        case GsPriv::EXTBUF:   return extbuf_;
        case GsPriv::EXTDATA:  return extdata_;
        case GsPriv::EXTWRITE: return extwrite_;
        case GsPriv::BGCOLOR:  return bgcolor_;
        case GsPriv::CSR: {
            // REV=0x1B, ID=0x55, FIFO=EMPTY(1<<14), FIELD=(odd_field_<<13)
            uint64_t r = (csr_ & 0x1Fu) | (1ULL << 14) | (0x55ULL << 24) | (0x1BULL << 16);
            if (odd_field_) r |= (1ULL << 13);
            return r;
        }
        case GsPriv::IMR:      return imr_;
        case GsPriv::BUSDIR:   return busdir_;
        case GsPriv::SIGLBLID: return siglblid_;
        default:               return 0;
    }
}

void Gs::vblank(bool odd_field) {
    odd_field_ = odd_field;
    ++frame_index_;
    flush_draws();
    signal_irq(GsIrqEvent::VSINT, 1u << 3, 1u << 11);
    const GsDisplayInfo disp = current_display_info();
    if (renderer_) {
        renderer_->present_frame(*this, disp);
    }
    if (on_display_flip) {
        on_display_flip(disp);
    }
}

// ============================================================================
// Save-State Serialization (Deterministic 4 MiB VRAM + 2 KiB CLUT + Registers)
// ============================================================================

void Gs::save_state(StateWriter& w) const {
    w.write_u32(1u); // GS state sub-version
    w.write_bytes(vram_, GS_VRAM_SIZE);
    w.write_bytes(clut_, sizeof(clut_));

    w.write_pod(ctx_[0]);
    w.write_pod(ctx_[1]);
    w.write_u64(prim_);
    w.write_u64(prmode_);
    w.write_u64(prmodecont_);
    w.write_u64(eff_prim_);
    w.write_u64(texclut_);
    w.write_u64(scanmsk_);
    w.write_u64(texa_);
    w.write_u64(fogcol_);
    w.write_u64(dimx_);
    w.write_u64(dthe_);
    w.write_u64(colclamp_);
    w.write_u64(pabe_);

    w.write_u8(cur_r_);
    w.write_u8(cur_g_);
    w.write_u8(cur_b_);
    w.write_u8(cur_a_);
    w.write_u8(cur_fog_);
    w.write_f32(cur_s_);
    w.write_f32(cur_t_);
    w.write_f32(cur_q_);
    w.write_u16(cur_u_);
    w.write_u16(cur_v_);
    w.write_u32(vqueue_len_);
    for (uint32_t i = 0; i < 4u; ++i) w.write_pod(vqueue_[i]);

    w.write_u64(bitbltbuf_);
    w.write_u64(trxpos_);
    w.write_u64(trxreg_);
    w.write_u32(trxdir_);
    w.write_u32(trx_x_);
    w.write_u32(trx_y_);
    w.write_u32(trx_w_);
    w.write_u32(trx_h_);
    w.write_u32(trx_dbp_);
    w.write_u32(trx_dbw_);
    w.write_u32(trx_dsax_);
    w.write_u32(trx_dsay_);
    w.write_u32(trx_sbp_);
    w.write_u32(trx_sbw_);
    w.write_u32(trx_ssax_);
    w.write_u32(trx_ssay_);
    w.write_u8(static_cast<uint8_t>(trx_dpsm_));
    w.write_u8(static_cast<uint8_t>(trx_spsm_));

    w.write_u64(pmode_);
    w.write_u64(smode1_);
    w.write_u64(smode2_);
    w.write_u64(srfsh_);
    w.write_u64(synch1_);
    w.write_u64(synch2_);
    w.write_u64(syncv_);
    w.write_u64(dispfb1_);
    w.write_u64(display1_);
    w.write_u64(dispfb2_);
    w.write_u64(display2_);
    w.write_u64(extbuf_);
    w.write_u64(extdata_);
    w.write_u64(extwrite_);
    w.write_u64(bgcolor_);
    w.write_u64(csr_);
    w.write_u64(imr_);
    w.write_u64(busdir_);
    w.write_u64(siglblid_);

    w.write_bool(odd_field_);
    w.write_u64(frame_index_);
    w.write_u64(draw_count_);
    w.write_u64(transfer_count_);

    const GsExtras& ex = *extras_;
    w.write_u32(ex.cbp0);
    w.write_u32(ex.cbp1);
    w.write_bool(ex.clut_loaded);
    w.write_bytes(ex.carry24, sizeof(ex.carry24));
    w.write_u32(ex.carry24_len);
    w.write_u32(ex.lh_x);
    w.write_u32(ex.lh_y);
}

bool Gs::load_state(StateReader& r) {
    const uint32_t ver = r.read_u32();
    if (!r.ok() || ver != 1u) {
        r.fail();
        return false;
    }
    if (!r.read_bytes(vram_, GS_VRAM_SIZE)) return false;
    if (!r.read_bytes(clut_, sizeof(clut_))) return false;

    if (!r.read_pod(ctx_[0]) || !r.read_pod(ctx_[1])) return false;
    prim_       = r.read_u64();
    prmode_     = r.read_u64();
    prmodecont_ = r.read_u64();
    eff_prim_   = r.read_u64();
    texclut_    = r.read_u64();
    scanmsk_    = r.read_u64();
    texa_       = r.read_u64();
    fogcol_     = r.read_u64();
    dimx_       = r.read_u64();
    dthe_       = r.read_u64();
    colclamp_   = r.read_u64();
    pabe_       = r.read_u64();

    cur_r_      = r.read_u8();
    cur_g_      = r.read_u8();
    cur_b_      = r.read_u8();
    cur_a_      = r.read_u8();
    cur_fog_    = r.read_u8();
    cur_s_      = r.read_f32();
    cur_t_      = r.read_f32();
    cur_q_      = r.read_f32();
    cur_u_      = r.read_u16();
    cur_v_      = r.read_u16();
    vqueue_len_ = std::min<uint32_t>(r.read_u32(), 4u);
    for (uint32_t i = 0; i < 4u; ++i) {
        if (!r.read_pod(vqueue_[i])) return false;
    }

    bitbltbuf_  = r.read_u64();
    trxpos_     = r.read_u64();
    trxreg_     = r.read_u64();
    trxdir_     = r.read_u32();
    trx_x_      = r.read_u32();
    trx_y_      = r.read_u32();
    trx_w_      = r.read_u32();
    trx_h_      = r.read_u32();
    trx_dbp_    = r.read_u32();
    trx_dbw_    = r.read_u32();
    trx_dsax_   = r.read_u32();
    trx_dsay_   = r.read_u32();
    trx_sbp_    = r.read_u32();
    trx_sbw_    = r.read_u32();
    trx_ssax_   = r.read_u32();
    trx_ssay_   = r.read_u32();
    trx_dpsm_   = static_cast<GsPsm>(r.read_u8());
    trx_spsm_   = static_cast<GsPsm>(r.read_u8());

    pmode_      = r.read_u64();
    smode1_     = r.read_u64();
    smode2_     = r.read_u64();
    srfsh_      = r.read_u64();
    synch1_     = r.read_u64();
    synch2_     = r.read_u64();
    syncv_      = r.read_u64();
    dispfb1_    = r.read_u64();
    display1_   = r.read_u64();
    dispfb2_    = r.read_u64();
    display2_   = r.read_u64();
    extbuf_     = r.read_u64();
    extdata_    = r.read_u64();
    extwrite_   = r.read_u64();
    bgcolor_    = r.read_u64();
    csr_        = r.read_u64();
    imr_        = r.read_u64();
    busdir_     = r.read_u64();
    siglblid_   = r.read_u64();

    odd_field_      = r.read_bool();
    frame_index_    = r.read_u64();
    draw_count_     = r.read_u64();
    transfer_count_ = r.read_u64();

    const uint32_t cbp0        = r.read_u32();
    const uint32_t cbp1        = r.read_u32();
    const bool     clut_loaded = r.read_bool();
    uint8_t        carry24[3]  = {};
    if (!r.read_bytes(carry24, sizeof(carry24))) return false;
    const uint32_t carry24_len = std::min<uint32_t>(r.read_u32(), 3u);
    const uint32_t lh_x        = r.read_u32();
    const uint32_t lh_y        = r.read_u32();
    if (!r.ok()) return false;

    // Clear queued draws & reset derived caches/VQ memos; bump all generations so MetalRenderer reloads fresh!
    pending_calls_.clear();
    pending_verts_.clear();
    state_dirty_gen_ = 1;
    last_call_gen_   = 0;
    last_norm_type_  = 0xFF;

    GsExtras& ex = *extras_;
    ex.reset();
    ex.cbp0        = cbp0;
    ex.cbp1        = cbp1;
    ex.clut_loaded = clut_loaded;
    std::memcpy(ex.carry24, carry24, sizeof(carry24));
    ex.carry24_len = carry24_len;
    ex.lh_x        = lh_x;
    ex.lh_y        = lh_y;

    for (uint32_t i = 0; i < GS_NUM_PAGES; ++i) ++page_gen_[i];
    ++vram_gen_;
    ++clut_gen_;
    ++texflush_epoch_;
    return true;
}

} // namespace cod3
