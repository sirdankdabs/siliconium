#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>
#import <MetalFX/MetalFX.h>
#import <QuartzCore/CAMetalLayer.h>

#include "cod3/metal_renderer.hpp"
#include "shaders_metal_src.hpp"

#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstddef>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <limits>
#include <list>
#include <mutex>
#include <type_traits>
#include <unistd.h>
#include <unordered_map>
#include <vector>
#if defined(__aarch64__)
#include <arm_neon.h>
#endif

namespace cod3 {

namespace {

// Must match shaders.metal structs byte-for-byte!
struct alignas(16) GsGpuVertex {
    float    pos_x, pos_y;
    float    z_norm;
    uint32_t rgba;
    float    s, t, q;
    float    u, v;
    float    fog;
    uint32_t draw_idx;
    uint32_t pad0;
};
static_assert(sizeof(GsGpuVertex) == 48, "GsGpuVertex layout mismatch");

struct alignas(16) GsDrawUniform {
    float    inv_rt_w, inv_rt_h;
    float    inv_tex_w, inv_tex_h;
    float    tex_w, tex_h;
    float    uv_clamp_min_x, uv_clamp_min_y;
    float    uv_clamp_max_x, uv_clamp_max_y;
    float    rt_uv_scale_x, rt_uv_scale_y;
    float    fog_r, fog_g, fog_b, fog_a;
    uint32_t flags;
    uint32_t modes;
    uint32_t blend;
    uint32_t fbmsk;
    uint32_t region_u;
    uint32_t region_v;
    float    lod_k;
    float    rt_scale;
};
static_assert(sizeof(GsDrawUniform) == 96, "GsDrawUniform size mismatch");
static_assert(offsetof(GsDrawUniform, rt_uv_scale_x) == 40, "GsDrawUniform rt_uv_scale offset mismatch");
static_assert(offsetof(GsDrawUniform, fog_r) == 48, "GsDrawUniform fog_color offset mismatch");
static_assert(offsetof(GsDrawUniform, flags) == 64, "GsDrawUniform flags offset mismatch");

struct alignas(16) PresentUniform {
    float    src_w, src_h;
    float    inv_src_w, inv_src_h;
    float    vp_sx, vp_sy, vp_ox, vp_oy;
    uint32_t use_bicubic;
    uint32_t pad0, pad1, pad2;
};
static_assert(sizeof(PresentUniform) == 48, "PresentUniform size mismatch");
static_assert(offsetof(PresentUniform, vp_sx) == 16, "PresentUniform viewport_uv offset mismatch");
static_assert(offsetof(PresentUniform, use_bicubic) == 32, "PresentUniform use_bicubic offset mismatch");

struct alignas(16) DepthToAlphaUniform {
    float    z_max;
    uint32_t shift;
    uint32_t pad0;
    uint32_t pad1;
};
static_assert(sizeof(DepthToAlphaUniform) == 16, "DepthToAlphaUniform size mismatch");

constexpr uint32_t F_TME             = 1u << 0;
constexpr uint32_t F_FST             = 1u << 1;
constexpr uint32_t F_FGE             = 1u << 2;
constexpr uint32_t F_ABE             = 1u << 3;
constexpr uint32_t F_ATE             = 1u << 4;
constexpr uint32_t F_DATE            = 1u << 5;
constexpr uint32_t F_DATM            = 1u << 6;
constexpr uint32_t F_TCC             = 1u << 7;
constexpr uint32_t F_COLCLAMP        = 1u << 8;
constexpr uint32_t F_PABE            = 1u << 9;
constexpr uint32_t F_FBA             = 1u << 10;
constexpr uint32_t F_IS_SPRITE       = 1u << 11;
constexpr uint32_t F_USE_ANISO       = 1u << 12;
constexpr uint32_t F_CLAMP_SPRITE_UV = 1u << 13;
constexpr uint32_t F_BILINEAR_MAG    = 1u << 14;
constexpr uint32_t F_BILINEAR_MIN    = 1u << 15;
constexpr uint32_t F_RTT_CLUT_R8     = 1u << 16;

constexpr int    kMaxInFlight      = 3;
constexpr size_t kMaxTexCacheCount = 2048;
constexpr size_t kMaxTexCacheBytes = 256u * 1024u * 1024u;
constexpr size_t kMaxTexPoolBytes  = 96u * 1024u * 1024u;
constexpr uint32_t kMaxRtDim       = 8192u; // Apple Silicon supports 16384; keeps eff_sx==eff_sy==scale up to 6x 1024!
constexpr int    kScenePsoCount    = 15;    // 0:opaque, 1:atest, 2:prog, 3:add, 4:add_at, 5:alpha, 6:alpha_at, 7:sub, 8:sub_at, 9:prog_earlyz, 10:revsub_scale, 11:revsub_scale_at, 12:fused_depth_fog_alpha, 13:fused_depth_fog_prog, 14:opaque_3d_mod_aniso
constexpr int    kSceneMrtPsoCount = 18;    // In-tile fused Pass 3+5 MRT PSOs (incl. Single-Source HW Alpha/RevSub-Scale 3D fast paths!)
constexpr int    kWriteMaskCount   = 4;     // 0:All, 1:RGB (fbmsk=0xFF000000), 2:Alpha (0x00FFFFFF), 3:None (0xFFFFFFFF)

// Zero-initialization-free POD scratch buffer eliminating __bzero on texture decode/staging!
template <typename T>
class RawPodBuffer {
    static_assert(std::is_trivially_copyable_v<T>, "RawPodBuffer requires trivially copyable T");
public:
    RawPodBuffer() noexcept = default;
    ~RawPodBuffer() noexcept { std::free(ptr_); }
    RawPodBuffer(const RawPodBuffer&) = delete;
    RawPodBuffer& operator=(const RawPodBuffer&) = delete;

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

    bool resize_uninit(size_t new_size) noexcept {
        if (new_size > cap_ && !reserve(new_size)) return false;
        size_ = new_size;
        return true;
    }

private:
    T*     ptr_  = nullptr;
    size_t size_ = 0;
    size_t cap_  = 0;
};

inline uint64_t hash_mix(uint64_t h, uint64_t v) noexcept {
    h ^= v + 0x9E3779B97F4A7C15ULL + (h << 6) + (h >> 2);
    return h;
}

inline uint64_t hash_bytes(const void* ptr, size_t len, uint64_t seed = 0xCBF29CE484222325ULL) noexcept {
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
            h0 = hash_mix(h0, w0);
            h1 = hash_mix(h1, w1);
            h2 = hash_mix(h2, w2);
            h3 = hash_mix(h3, w3);
        }
        h = hash_mix(hash_mix(h0, h1), hash_mix(h2, h3));
    }
    for (; i + 8u <= len; i += 8u) {
        uint64_t w;
        std::memcpy(&w, p + i, 8);
        h = hash_mix(h, w);
    }
    for (; i < len; ++i) {
        h ^= p[i];
        h *= 0x100000001B3ULL;
    }
    return h;
}

inline uint32_t expand_clut16(uint16_t raw, uint64_t texa) noexcept {
    const uint32_t r = (static_cast<uint32_t>(raw) & 0x1Fu) << 3;
    const uint32_t g = ((static_cast<uint32_t>(raw) >> 5) & 0x1Fu) << 3;
    const uint32_t b = ((static_cast<uint32_t>(raw) >> 10) & 0x1Fu) << 3;
    const uint32_t ta0 = static_cast<uint32_t>(texa & 0xFFu);
    const uint32_t aem = static_cast<uint32_t>((texa >> 15) & 1u);
    const uint32_t ta1 = static_cast<uint32_t>((texa >> 32) & 0xFFu);
    uint32_t a;
    if (raw & 0x8000u) a = ta1;
    else if (aem && (raw & 0x7FFFu) == 0u) a = 0u;
    else a = ta0;
    return r | (g << 8) | (b << 16) | (a << 24);
}

inline uint32_t expand_clut24(uint32_t raw, uint64_t texa) noexcept {
    const uint32_t rgb = raw & 0x00FFFFFFu;
    const uint32_t ta0 = static_cast<uint32_t>(texa & 0xFFu);
    const uint32_t aem = static_cast<uint32_t>((texa >> 15) & 1u);
    const uint32_t a = (aem && rgb == 0u) ? 0u : ta0;
    return rgb | (a << 24);
}

inline uint32_t z_mask_for_psm(GsPsm zpsm) noexcept {
    switch (zpsm) {
        case GsPsm::PSMZ24:  return 0x00FFFFFFu;
        case GsPsm::PSMZ16:
        case GsPsm::PSMZ16S: return 0x0000FFFFu;
        default:             return 0xFFFFFFFFu;
    }
}

inline double z_max_for_psm(GsPsm zpsm) noexcept {
    return static_cast<double>(z_mask_for_psm(zpsm));
}

inline float extract_alias_clear_z(const GsVertex& v, GsPsm fpsm, GsPsm zpsm) noexcept {
    if (zpsm == GsPsm::PSMZ16 || zpsm == GsPsm::PSMZ16S) {
        uint32_t z16 = 0;
        if (fpsm == GsPsm::PSMCT16 || fpsm == GsPsm::PSMCT16S) {
            z16 = static_cast<uint32_t>(v.r >> 3) |
                  (static_cast<uint32_t>(v.g >> 3) << 5) |
                  (static_cast<uint32_t>(v.b >> 3) << 10) |
                  (static_cast<uint32_t>((v.a >> 7) & 1u) << 15);
        } else {
            z16 = static_cast<uint32_t>(v.r) | (static_cast<uint32_t>(v.g) << 8);
        }
        return static_cast<float>(static_cast<double>(z16) / 65535.0);
    }
    if (zpsm == GsPsm::PSMZ24) {
        const uint32_t z24 = static_cast<uint32_t>(v.r) |
                             (static_cast<uint32_t>(v.g) << 8) |
                             (static_cast<uint32_t>(v.b) << 16);
        return static_cast<float>(static_cast<double>(z24) / static_cast<double>(0x00FFFFFFu));
    }
    const uint32_t z32 = static_cast<uint32_t>(v.r) |
                         (static_cast<uint32_t>(v.g) << 8) |
                         (static_cast<uint32_t>(v.b) << 16) |
                         (static_cast<uint32_t>(v.a) << 24);
    return static_cast<float>(static_cast<double>(z32) / static_cast<double>(0xFFFFFFFFu));
}

inline void mip_base_bw(const GsContext& ctx, uint32_t lvl, uint32_t tw, uint32_t th,
                        uint32_t& out_bp, uint32_t& out_bw) noexcept {
    const uint32_t base_bp = static_cast<uint32_t>(ctx.tex0 & 0x3FFFu);
    const uint32_t base_bw = static_cast<uint32_t>((ctx.tex0 >> 14) & 0x3Fu);
    if (lvl == 0) {
        out_bp = base_bp;
        out_bw = base_bw;
        return;
    }
    if (lvl <= 3) {
        const uint32_t shift = (lvl - 1u) * 20u;
        out_bp = static_cast<uint32_t>((ctx.miptbp1 >> shift) & 0x3FFFu);
        out_bw = static_cast<uint32_t>((ctx.miptbp1 >> (shift + 14u)) & 0x3Fu);
    } else if (lvl <= 6) {
        const uint32_t shift = (lvl - 4u) * 20u;
        out_bp = static_cast<uint32_t>((ctx.miptbp2 >> shift) & 0x3FFFu);
        out_bw = static_cast<uint32_t>((ctx.miptbp2 >> (shift + 14u)) & 0x3Fu);
    } else {
        out_bp = base_bp;
        out_bw = base_bw;
    }
    // TEX1.MTBA (bit 9): auto-derive mip 1..3 addresses when MTBA=1
    if (((ctx.tex1 >> 9) & 1u) && lvl <= 3) {
        const GsPsm psm = static_cast<GsPsm>((ctx.tex0 >> 20) & 0x3Fu);
        const uint32_t bpp = (psm == GsPsm::PSMT4) ? 4u :
                             (psm == GsPsm::PSMT8) ? 8u :
                             (psm == GsPsm::PSMCT16 || psm == GsPsm::PSMCT16S) ? 16u : 32u;
        uint32_t bp = base_bp;
        uint32_t bw = base_bw;
        for (uint32_t l = 1; l <= lvl; ++l) {
            const uint32_t pw = 1u << ((tw >= l) ? (tw - (l - 1u)) : 0u);
            const uint32_t ph = 1u << ((th >= l) ? (th - (l - 1u)) : 0u);
            const uint32_t bytes = (pw * ph * bpp + 7u) / 8u;
            bp = (bp + std::max<uint32_t>(1u, (bytes + 255u) / 256u)) & 0x3FFFu;
            bw = std::max<uint32_t>(1u, bw >> 1);
        }
        out_bp = bp;
        out_bw = bw;
    }
}

inline uint64_t hash_tex_pages(const uint64_t* page_gen, uint32_t bp, uint32_t bw,
                               GsPsm psm, uint32_t w, uint32_t h, uint64_t seed,
                               uint64_t* out_page_mask = nullptr) noexcept {
    uint32_t pw = 64u, ph = 32u, bpp = 32u;
    switch (psm) {
        case GsPsm::PSMCT16:
        case GsPsm::PSMCT16S:
        case GsPsm::PSMZ16:
        case GsPsm::PSMZ16S: pw = 64u; ph = 64u; bpp = 16u; break;
        case GsPsm::PSMT8:   pw = 128u; ph = 64u; bpp = 8u; break;
        case GsPsm::PSMT4:   pw = 128u; ph = 128u; bpp = 4u; break;
        default:             pw = 64u; ph = 32u; bpp = 32u; break;
    }
    const uint32_t per_row   = std::max<uint32_t>(1u, (std::max<uint32_t>(1u, bw) * 64u) / pw);
    const uint32_t px_pages  = (w + pw - 1u) / pw;
    const uint32_t py_pages  = (h + ph - 1u) / ph;
    const uint32_t base_byte = bp * 256u;
    const uint32_t tex_bytes = std::max<uint32_t>(1u, (w * h * bpp + 7u) / 8u);
    // Unaligned sub-page swizzled textures can touch blocks up to block 31 inside the 8 KiB page,
    // crossing into page p0+1 even when tex_bytes < 8192.
    const uint32_t page_span = ((bp & 31u) != 0u) ? GS_PAGE_SIZE : std::min<uint32_t>(GS_PAGE_SIZE, tex_bytes);
    uint64_t hval = seed;
    for (uint32_t py = 0; py < py_pages; ++py) {
        const uint32_t row_off = py * per_row;
        for (uint32_t px = 0; px < px_pages; ++px) {
            const uint32_t b0 = base_byte + (px + row_off) * GS_PAGE_SIZE;
            const uint32_t p0 = (b0 & GS_VRAM_MASK) >> 13;
            const uint32_t p1 = ((b0 + page_span - 1u) & GS_VRAM_MASK) >> 13;
            hval = hash_mix(hval, page_gen[p0]);
            if (out_page_mask) out_page_mask[p0 >> 6] |= (1ULL << (p0 & 63u));
            if (p1 != p0) {
                hval = hash_mix(hval, page_gen[p1]);
                if (out_page_mask) out_page_mask[p1 >> 6] |= (1ULL << (p1 & 63u));
            }
        }
    }
    return hval;
}

// PS2 GS page block maps for exact sub-page VRAM content hashing
constexpr uint8_t kBlkMapCT32[4][8] = {
    { 0,  1,  4,  5, 16, 17, 20, 21},
    { 2,  3,  6,  7, 18, 19, 22, 23},
    { 8,  9, 12, 13, 24, 25, 28, 29},
    {10, 11, 14, 15, 26, 27, 30, 31},
};
constexpr uint8_t kBlkMapCT16[8][4] = {
    { 0,  2,  8, 10}, { 1,  3,  9, 11},
    { 4,  6, 12, 14}, { 5,  7, 13, 15},
    {16, 18, 24, 26}, {17, 19, 25, 27},
    {20, 22, 28, 30}, {21, 23, 29, 31},
};
constexpr uint8_t kBlkMapCT16S[8][4] = {
    { 0,  2, 16, 18}, { 1,  3, 17, 19},
    { 8, 10, 24, 26}, { 9, 11, 25, 27},
    { 4,  6, 20, 22}, { 5,  7, 21, 23},
    {12, 14, 28, 30}, {13, 15, 29, 31},
};

inline uint64_t hash_vram_span(const uint8_t* vram, uint32_t offset, uint32_t len, uint64_t seed) noexcept {
    const uint32_t start = offset & GS_VRAM_MASK;
    if (start + len <= GS_VRAM_SIZE) {
        return hash_bytes(vram + start, len, seed);
    }
    const uint32_t first = GS_VRAM_SIZE - start;
    uint64_t h = hash_bytes(vram + start, first, seed);
    return hash_bytes(vram, len - first, h);
}

inline uint64_t hash_vram_mip_content(const uint8_t* vram, uint32_t bp, uint32_t bw,
                                      GsPsm psm, uint32_t w, uint32_t h, uint64_t seed) noexcept {
    uint32_t pw = 64u, ph = 32u;
    switch (psm) {
        case GsPsm::PSMCT16:
        case GsPsm::PSMCT16S:
        case GsPsm::PSMZ16:
        case GsPsm::PSMZ16S: pw = 64u; ph = 64u; break;
        case GsPsm::PSMT8:   pw = 128u; ph = 64u; break;
        case GsPsm::PSMT4:   pw = 128u; ph = 128u; break;
        default:             pw = 64u; ph = 32u; break;
    }
    const uint32_t per_row   = std::max<uint32_t>(1u, (std::max<uint32_t>(1u, bw) * 64u) / pw);
    const uint32_t px_pages  = (w + pw - 1u) / pw;
    const uint32_t py_pages  = (h + ph - 1u) / ph;
    const uint32_t base_byte = bp * 256u;
    uint64_t hval = seed;

    if (w >= pw && h >= ph) {
        for (uint32_t py = 0; py < py_pages; ++py) {
            const uint32_t row_off = py * per_row;
            for (uint32_t px = 0; px < px_pages; ++px) {
                const uint32_t b0 = base_byte + (px + row_off) * GS_PAGE_SIZE;
                hval = hash_vram_span(vram, b0, GS_PAGE_SIZE, hval);
            }
        }
        return hval;
    }

    // Sub-page texture: hash ONLY the exact 256-byte GS blocks touched in canonical (by, bx) order!
    // Guarantees identical pixel_hash across ping-pong tbp/tbw slots AND ignores adjacent neighbor blocks!
    for (uint32_t py = 0; py < py_pages; ++py) {
        const uint32_t row_off = py * per_row;
        const uint32_t rem_h = std::min<uint32_t>(ph, h - py * ph);
        for (uint32_t px = 0; px < px_pages; ++px) {
            const uint32_t rem_w = std::min<uint32_t>(pw, w - px * pw);
            const uint32_t b0 = base_byte + (px + row_off) * GS_PAGE_SIZE;
            if (rem_w >= pw && rem_h >= ph) {
                hval = hash_vram_span(vram, b0, GS_PAGE_SIZE, hval);
            } else if (psm == GsPsm::PSMT8 || psm == GsPsm::PSMCT32 || psm == GsPsm::PSMCT24 ||
                       psm == GsPsm::PSMT8H || psm == GsPsm::PSMT4HL || psm == GsPsm::PSMT4HH) {
                const uint32_t bx_n = (psm == GsPsm::PSMT8) ? ((rem_w + 15u) >> 4) : ((rem_w + 7u) >> 3);
                const uint32_t by_n = (psm == GsPsm::PSMT8) ? ((rem_h + 15u) >> 4) : ((rem_h + 7u) >> 3);
                for (uint32_t by = 0; by < by_n; ++by) {
                    for (uint32_t bx = 0; bx < bx_n; ++bx) {
                        hval = hash_vram_span(vram, b0 + static_cast<uint32_t>(kBlkMapCT32[by][bx]) * 256u, 256u, hval);
                    }
                }
            } else if (psm == GsPsm::PSMT4 || psm == GsPsm::PSMCT16 || psm == GsPsm::PSMCT16S) {
                const uint32_t bx_n = (psm == GsPsm::PSMT4) ? ((rem_w + 31u) >> 5) : ((rem_w + 15u) >> 4);
                const uint32_t by_n = (psm == GsPsm::PSMT4) ? ((rem_h + 15u) >> 4) : ((rem_h + 7u) >> 3);
                const auto& bmap = (psm == GsPsm::PSMCT16S) ? kBlkMapCT16S : kBlkMapCT16;
                for (uint32_t by = 0; by < by_n; ++by) {
                    for (uint32_t bx = 0; bx < bx_n; ++bx) {
                        hval = hash_vram_span(vram, b0 + static_cast<uint32_t>(bmap[by][bx]) * 256u, 256u, hval);
                    }
                }
            } else {
                hval = hash_vram_span(vram, b0, GS_PAGE_SIZE, hval);
            }
        }
    }
    return hval;
}

// L1 slot-generation memoizer: maps a VRAM texture slot -> {last_gen_hash, cached_vram_pixel_hash}.
// When page_gen_[] is unchanged, O(1) hit avoids reading VRAM bytes; when COD3 re-expands or
// ping-pongs identical VQ pixels across scratch slots, L2 content_hash hits the existing MTLTexture!
struct TexSlotKey {
    uint32_t tbp = 0;
    uint16_t tbw = 0;
    uint8_t  psm = 0;
    uint8_t  tw = 0;
    uint8_t  th = 0;
    uint8_t  mxl = 0;
    uint64_t miptbp1 = 0;
    uint64_t miptbp2 = 0;
    bool operator==(const TexSlotKey& o) const noexcept {
        return tbp == o.tbp && tbw == o.tbw && psm == o.psm &&
               tw == o.tw && th == o.th && mxl == o.mxl &&
               miptbp1 == o.miptbp1 && miptbp2 == o.miptbp2;
    }
};

struct TexSlotKeyHash {
    size_t operator()(const TexSlotKey& k) const noexcept {
        uint64_t h = hash_mix(0x534C4F544B455931ULL,
                              (static_cast<uint64_t>(k.tbp) << 32) | (static_cast<uint64_t>(k.tbw) << 16) |
                              (static_cast<uint64_t>(k.psm) << 8) | k.mxl);
        h = hash_mix(h, (static_cast<uint64_t>(k.tw) << 8) | k.th);
        h = hash_mix(h, k.miptbp1);
        h = hash_mix(h, k.miptbp2);
        return static_cast<size_t>(h);
    }
};

struct TexSlotHashEntry {
    TexSlotKey key{};
    uint64_t   last_gen_hash = 0;
    uint64_t   pixel_hash = 0;
    uint32_t   epoch = 0;
};

// Keyed purely by canonical VRAM pixel content_hash + CLUT + format/dims (independent of scratch tbp/tbw!)
// -> eliminates 114/frame false misses on COD3 ping-pong/re-expanded VQ & streamed textures!
struct TexCacheKey {
    uint64_t content_hash = 0;
    uint8_t  psm = 0;
    uint8_t  tw = 0;
    uint8_t  th = 0;
    uint8_t  mxl = 0;
    uint64_t texa = 0;

    bool operator==(const TexCacheKey& o) const noexcept {
        return content_hash == o.content_hash && psm == o.psm &&
               tw == o.tw && th == o.th && mxl == o.mxl && texa == o.texa;
    }
};

struct TexCacheKeyHash {
    size_t operator()(const TexCacheKey& k) const noexcept {
        uint64_t h = hash_mix(0x5445584341434845ULL, k.content_hash);
        h = hash_mix(h, (static_cast<uint64_t>(k.psm) << 24) | (static_cast<uint64_t>(k.tw) << 16) |
                        (static_cast<uint64_t>(k.th) << 8) | k.mxl);
        h = hash_mix(h, k.texa);
        return static_cast<size_t>(h);
    }
};

struct TexCacheEntry {
    id<MTLTexture>                     tex = nil;
    uint64_t                           last_frame_id = 0;
    size_t                             bytes = 0;
    uint32_t                           pool_key = 0;
    bool                               alpha_le_128 = false;
    uint8_t                            min_tex_a = 0;
    uint8_t                            max_tex_a = 255;
    uint8_t                            first_valid_mip = 0;
    std::list<TexCacheKey>::iterator   lru_it;
};

struct ClutTexEntry {
    id<MTLTexture> tex = nil;
    uint64_t       pal_hash = 0;
    uint64_t       last_frame_id = 0;
};

struct RetiredTex {
    id<MTLTexture> tex = nil;
    uint32_t       pool_key = 0;
    size_t         bytes = 0;
};

struct PendingTexUpload {
    id<MTLTexture> tex = nil;
    uint32_t       mip_level = 0;
    uint32_t       width = 0;
    uint32_t       height = 0;
    size_t         staging_offset = 0;
    size_t         bytes_per_row = 0;
};

struct RtEntry {
    uint32_t       fbp = 0;
    uint32_t       fbw = 0;
    GsPsm          fpsm = GsPsm::PSMCT32;
    uint32_t       native_w = 640;
    uint32_t       native_h = 448;
    uint32_t       rt_scale = 2;
    uint32_t       scaled_w = 0;
    uint32_t       scaled_h = 0;
    float          eff_sx = 1.0f;
    float          eff_sy = 1.0f;
    id<MTLTexture> color_tex = nil;
    id<MTLTexture> alpha_idx_tex = nil; // R8Unorm sidecar written by Pass 4 depth_to_alpha (zero blit in Pass 5!)
    bool           alpha_idx_valid = false;
    uint64_t       last_gpu_write_seq = 0;
    uint64_t       last_vram_write_seq = 0;
    bool           initialized = false;
};

struct DepthEntry {
    uint32_t       zbp = 0;
    uint32_t       fbw = 0;
    uint32_t       scaled_w = 0;
    uint32_t       scaled_h = 0;
    id<MTLTexture> depth_tex = nil;
    bool           initialized = false;
    bool           pending_clear = false;
    double         pending_clear_z = 0.0;
};

struct RecordedDraw {
    uint32_t       fbp = 0;
    uint32_t       fbw = 0;
    GsPsm          fpsm = GsPsm::PSMCT32;
    uint32_t       zbp = 0;
    GsPsm          zpsm = GsPsm::PSMZ32;
    uint32_t       rt_native_w = 640;
    uint32_t       rt_native_h = 448;
    uint32_t       sc_x0 = 0, sc_y0 = 0, sc_x1 = 639, sc_y1 = 447;
    uint32_t       first_vertex = 0;
    uint32_t       vertex_count = 0;
    uint32_t       uniform_idx = 0;
    uint8_t        prim_kind = 3; // 0=point, 1=line, 3=tri
    uint8_t        pso_kind = 0;  // 0..9 scene PSO family
    uint8_t        wm_idx = 0;    // 0=All, 1=RGB, 2=Alpha, 3=None
    uint8_t        ztst = 1;      // 0..3
    bool           zwrite = false;
    uint8_t        wm_u_clamp = 0;
    uint8_t        wm_v_clamp = 0;
    bool           is_clear = false;
    bool           is_z_clear_only = false;
    bool           is_depth_to_alpha = false;
    bool           skip_fused = false;
    bool           rtt_direct_depth_fog = false;
    uint32_t       rtt_depth_zbp = 0;
    uint8_t        d2a_shift = 8;
    float          clear_r = 0.0f, clear_g = 0.0f, clear_b = 0.0f, clear_a = 0.0f;
    float          clear_z = 0.0f;
    bool           clear_has_z = false;
    bool           self_feedback = false;
    bool           self_fb_preserves_alpha = false;
    bool           rtt_use_alpha_idx_r8 = false;
    uint8_t        fast_3d_mod = 0; // 0=none, 1=3D MODULATE HW Aniso, 2=3D MODULATE Mip0 Linear
    int32_t        rtt_src_fbp = -1;
    id<MTLTexture> tex = nil;
    id<MTLTexture> clut_tex = nil;
};

struct RingSlot {
    id<MTLBuffer>  vbuf = nil;
    id<MTLBuffer>  ubuf = nil;
    id<MTLBuffer>  staging = nil;
    size_t         vcap = 0;
    size_t         ucap = 0;
    size_t         scap = 0;
    id<MTLTexture> vram_disp_tex = nil;
    uint32_t       vram_disp_w = 0;
    uint32_t       vram_disp_h = 0;
    std::vector<RetiredTex> retired_texs;
};

} // namespace

// ============================================================================
// MetalRenderer::Impl
// ============================================================================

struct MetalRenderer::Impl {
    RendererConfig cfg{};
    bool initialized = false;
    std::atomic<bool> paused{false};

    id<MTLDevice>         device = nil;
    id<MTLCommandQueue>   queue = nil;
    id<MTLLibrary>        library = nil;
    id<MTLBinaryArchive>  archive = nil;
    std::string           archive_path;
    CAMetalLayer*         layer = nil;

    // Scene Shader Functions, PSOs & Depth States
    id<MTLFunction>            fn_vs_gs = nil;
    id<MTLFunction>            fn_fs_scene[kScenePsoCount] = {};
    id<MTLRenderPipelineState> pso_scene[kScenePsoCount][kWriteMaskCount][2] = {}; // [kind][wm][has_depth]
    id<MTLFunction>            fn_fs_scene_mrt[kSceneMrtPsoCount] = {};
    id<MTLRenderPipelineState> pso_scene_mrt[kSceneMrtPsoCount][kWriteMaskCount][2] = {}; // [mrt_kind][wm][zwrite_c1]
    id<MTLRenderPipelineState> pso_depth_to_alpha = nil;
    id<MTLRenderPipelineState> pso_depth_to_r8 = nil;
    id<MTLDepthStencilState>   dss[4][2] = {};           // [ztst 0..3][zwrite 0..1]
    id<MTLRenderPipelineState> pso_present_bgra = nil;
    id<MTLRenderPipelineState> pso_present_rgba = nil;
    id<MTLRenderPipelineState> pso_overlay_bgra = nil;
    id<MTLRenderPipelineState> pso_overlay_rgba = nil;

    // Memoryless tile-Z sidecar (R32F) & memoryless Depth32F for zero-DRAM in-tile fused depth-fog!
    id<MTLTexture> tile_z_tex = nil;
    uint32_t       tile_z_w = 0;
    uint32_t       tile_z_h = 0;
    id<MTLTexture> depth_memless_tex = nil;
    uint32_t       depth_memless_w = 0;
    uint32_t       depth_memless_h = 0;

    // Samplers
    id<MTLSamplerState> samp_aniso[2][2] = {};
    id<MTLSamplerState> samp_lin[2][2] = {};
    id<MTLSamplerState> samp_near = nil;
    id<MTLSamplerState> samp_present = nil;

    // Dummy 1x1 white texture for untextured draws
    id<MTLTexture> white_tex = nil;

    // Headless offscreen output target (RGBA8Unorm Private for AGX lossless compression!)
    id<MTLTexture> offscreen_tex = nil;
    uint32_t       offscreen_w = 0;
    uint32_t       offscreen_h = 0;

    // Optional Apple MetalFX Spatial Upscaler (macOS 13.0+ Apple Silicon, cleanly gated with fallback)
    std::atomic<bool> metalfx_enabled{false};
    bool              metalfx_override_set = false;
    bool              metalfx_override_val = false;
    id                metalfx_scaler = nil;
    id<MTLTexture>    metalfx_out_tex = nil;
    uint32_t          metalfx_in_w = 0;
    uint32_t          metalfx_in_h = 0;
    uint32_t          metalfx_out_w = 0;
    uint32_t          metalfx_out_h = 0;
    uint32_t          last_drawable_w = 0;
    uint32_t          last_drawable_h = 0;

    // CPU decode scratch for direct VRAM display fallback (boot logos, IPU FMVs)
    RawPodBuffer<uint32_t> vram_disp_buf;

    // Scratch texture for self-feedback RTT blits
    id<MTLTexture> feedback_tex = nil;
    uint32_t       feedback_w = 0;
    uint32_t       feedback_h = 0;

    // Retained immutable HUD overlay texture (swapped atomically, NEVER unretained!)
    std::mutex     overlay_mtx;
    id<MTLTexture> overlay_tex = nil;

    // Triple-buffered submission ring
    dispatch_semaphore_t in_flight_sem = nil;
    RingSlot             ring[kMaxInFlight];
    int                  ring_idx = 0;
    id<MTLCommandBuffer> last_pcb = nil;
    id<MTLTexture>       last_presented_src = nil;

    // Pools & caches
    std::unordered_map<uint32_t, RtEntry>                 rt_pool;           // key = fbp
    RtEntry*                                              rt_by_fbp[GS_NUM_PAGES] = {};
    uint32_t                                              rt_min_page = 512u;
    uint32_t                                              rt_max_page_end = 0u;
    std::unordered_map<uint64_t, DepthEntry>              depth_pool;        // key = (zbp<<32)|(sw<<16)|sh
    GsPsm                                                 known_zbp_psm[GS_NUM_PAGES] = {};
    bool                                                  known_zbp_valid[GS_NUM_PAGES] = {};
    bool                                                  known_disp_fbp[GS_NUM_PAGES] = {};
    uint32_t                                              known_zbp_list[32] = {};
    uint32_t                                              known_zbp_count = 0;
    std::unordered_map<uint32_t, double>                  pending_zbp_clear; // deferred alias Z clears before alloc
    // Flat open-addressed L1 slot-generation memo table (zero heap nodes, O(1) epoch clear!)
    static constexpr uint32_t kSlotHashSize = 8192u;
    std::vector<TexSlotHashEntry> tex_slot_table;
    uint32_t                      tex_slot_epoch = 1;
    uint32_t                      tex_slot_count = 0;
    void clear_tex_slot_table() noexcept {
        ++tex_slot_epoch;
        if (tex_slot_epoch == 0u) {
            tex_slot_epoch = 1u;
            for (auto& e : tex_slot_table) e.epoch = 0u;
        }
        tex_slot_count = 0;
    }
    std::unordered_map<TexCacheKey, TexCacheEntry, TexCacheKeyHash>  tex_cache;
    std::list<TexCacheKey>                                tex_lru;           // O(1) MRU front -> LRU back
    std::unordered_map<uint32_t, std::vector<id<MTLTexture>>> tex_pool;      // recycled private MTLTextures
    std::vector<RetiredTex>                               pending_retired_texs;
    size_t                                                tex_pool_bytes = 0;
    uint64_t                                              cur_frame_id = 1;
    std::unordered_map<uint64_t, ClutTexEntry>            clut_tex_cache;    // 256x1 RGBA8 CLUTs for PSMT8H RTT
    size_t   tex_cache_bytes = 0;
    uint64_t write_seq = 1;

    // O(1) direct-mapped texture bind cache (1024 slots; zero map lookups, zero page hash, zero LRU splice
    // on steady-state draws; content-hashed clut_h keeps BOTH PSMCT32 & alternating PSMT8 materials O(1) hot!)
    struct FastTexBindSlot {
        uint64_t       tex0 = 0;
        uint64_t       tex1 = 0;
        uint64_t       miptbp1 = 0;
        uint64_t       miptbp2 = 0;
        uint64_t       texa = 0;
        uint64_t       texclut = 0;
        uint64_t       vram_gen = 0;
        uint64_t       clut_hash = 0;
        uint64_t       gen_h = 0;
        uint64_t       single_page_gen = 0;
        uint64_t       page_mask[8] = {};
        uint64_t       bind_epoch = 0;
        id<MTLTexture> tex = nil;
        uint16_t       single_page_idx = 0xFFFFu;
        uint8_t        first_valid_mip = 0;
        uint8_t        min_tex_a = 0;
        uint8_t        max_tex_a = 255;
        bool           alpha_le_128 = false;
    };
    static constexpr uint32_t kFastBindSize = 4096u;
    FastTexBindSlot           fast_bind[kFastBindSize];
    uint64_t                  fast_bind_epoch = 1;

    // O(1) 512-page NEON dirty-page bitmask tracker (skips multi-page compute_tex_gen_h in 8 ANDs!)
    alignas(64) uint64_t prev_pgen[GS_NUM_PAGES] = {};
    uint64_t             prev_pgen_vgen = 0;
    bool                 prev_pgen_init = false;
    uint64_t             frame_dirty_pages[8] = {};
    uint64_t             prev_frame_dirty_pages[8] = {};
    uint64_t             two_frame_dirty_pages[8] = {};
    uint64_t             frame_base_vgen = 0;
    uint64_t             prev_frame_base_vgen = 0;

    void sync_dirty_page_mask(const Gs& gs) noexcept {
        const uint64_t cur_vgen = gs.vram_gen();
        const uint64_t* pgen = gs.page_generations();
        if (!prev_pgen_init) {
            std::memcpy(prev_pgen, pgen, sizeof(prev_pgen));
            prev_pgen_vgen = cur_vgen;
            prev_pgen_init = true;
            std::memset(frame_dirty_pages, 0, sizeof(frame_dirty_pages));
            std::memset(prev_frame_dirty_pages, 0, sizeof(prev_frame_dirty_pages));
            std::memset(two_frame_dirty_pages, 0, sizeof(two_frame_dirty_pages));
            frame_base_vgen = cur_vgen;
            prev_frame_base_vgen = cur_vgen;
            return;
        }
        if (cur_vgen == prev_pgen_vgen) return;
        for (uint32_t w = 0; w < 8u; ++w) {
            uint64_t word = 0;
            const uint32_t base = w << 6;
#if defined(__aarch64__)
            for (uint32_t b = 0; b < 64u; b += 8u) {
                const uint64_t* a = pgen + base + b;
                const uint64_t* p = prev_pgen + base + b;
                const uint64x2_t d0 = veorq_u64(vld1q_u64(a + 0), vld1q_u64(p + 0));
                const uint64x2_t d1 = veorq_u64(vld1q_u64(a + 2), vld1q_u64(p + 2));
                const uint64x2_t d2 = veorq_u64(vld1q_u64(a + 4), vld1q_u64(p + 4));
                const uint64x2_t d3 = veorq_u64(vld1q_u64(a + 6), vld1q_u64(p + 6));
                const uint64x2_t any = vorrq_u64(vorrq_u64(d0, d1), vorrq_u64(d2, d3));
                if ((vgetq_lane_u64(any, 0) | vgetq_lane_u64(any, 1)) != 0ULL) {
                    for (uint32_t k = 0; k < 8u; ++k) {
                        if (a[k] != p[k]) {
                            word |= (1ULL << (b + k));
                            prev_pgen[base + b + k] = a[k];
                        }
                    }
                }
            }
#else
            for (uint32_t b = 0; b < 64u; ++b) {
                if (pgen[base + b] != prev_pgen[base + b]) {
                    word |= (1ULL << b);
                    prev_pgen[base + b] = pgen[base + b];
                }
            }
#endif
            if (word != 0ULL) {
                frame_dirty_pages[w] |= word;
                two_frame_dirty_pages[w] |= word;
            }
        }
        prev_pgen_vgen = cur_vgen;
    }

    void rotate_dirty_page_mask(const Gs& gs) noexcept {
        sync_dirty_page_mask(gs);
        std::memcpy(prev_frame_dirty_pages, frame_dirty_pages, sizeof(frame_dirty_pages));
        std::memcpy(two_frame_dirty_pages, frame_dirty_pages, sizeof(frame_dirty_pages));
        std::memset(frame_dirty_pages, 0, sizeof(frame_dirty_pages));
        prev_frame_base_vgen = frame_base_vgen;
        frame_base_vgen = gs.vram_gen();
    }

    // Memoized CLUT content hashes keyed by snapshot gen (per-snap_id 256-slot cache + fallback!)
    uint64_t cached_clut_gen       = 0;
    uint64_t cached_clut32_hash    = 0;
    uint64_t cached_clut16_lo_hash = 0;
    uint64_t cached_clut16_hi_hash = 0;
    bool     cached_clut32_valid    = false;
    bool     cached_clut16_lo_valid = false;
    bool     cached_clut16_hi_valid = false;
    uint64_t cached_clut4_valid_mask = 0; // bits [0..31]=16-bit csa 0..31, [32..47]=32-bit csa 0..15
    uint64_t cached_clut4_hashes[48] = {};
    uint64_t snap_hash_gen[256]     = {};
    uint64_t snap_hash_val[256]     = {};

    void invalidate_fast_bind(bool clear_refs) noexcept {
        ++fast_bind_epoch;
        if (clear_refs) {
            for (uint32_t i = 0; i < kFastBindSize; ++i) {
                fast_bind[i].tex = nil;
                fast_bind[i].bind_epoch = 0;
            }
        }
    }

    // Frame-local unlocked telemetry accumulators (flushed once/frame under stats_mtx)
    uint64_t frame_stat_draws = 0;
    uint64_t frame_stat_verts = 0;
    uint64_t frame_stat_tex_hits = 0;
    uint64_t frame_stat_tex_misses = 0;
    uint64_t frame_stat_tex_uploads = 0;

    // Frame-local accumulated draws & direct-mapped RingSlot::vbuf vertex cursor (ZERO 4-6 MB memcpy!)
    bool                          slot_acquired = false;
    size_t                        active_vert_count = 0;
    size_t                        active_vert_cap = 0;
    GsGpuVertex*                  active_vptr = nullptr;
    std::vector<GsDrawUniform>    frame_uniforms;
    std::vector<RecordedDraw>     frame_draws;
    RawPodBuffer<uint8_t>         frame_staging;
    std::vector<PendingTexUpload> frame_uploads;
    RawPodBuffer<uint32_t>        decode_scratch;

    // Telemetry
    mutable std::mutex stats_mtx;
    RendererStats      stats{};
    double             last_gpu_end_time = 0.0;
    std::chrono::steady_clock::time_point fps_t0 = std::chrono::steady_clock::now();
    uint64_t           fps_frames = 0;

    inline void mark_known_zbp(uint32_t zbp, GsPsm zpsm) noexcept {
        if (zbp >= GS_NUM_PAGES) return;
        if (!known_zbp_valid[zbp]) {
            known_zbp_valid[zbp] = true;
            if (known_zbp_count < 32u) known_zbp_list[known_zbp_count++] = zbp;
        }
        known_zbp_psm[zbp] = zpsm;
    }

    inline uint32_t effective_rt_scale(uint32_t fbp, uint32_t fbw, uint32_t nw, uint32_t nh, uint32_t cur_disp_fbp) const noexcept {
        uint32_t s = static_cast<uint32_t>(std::clamp(cfg.scale, 1, 6));
        // Non-display offscreen auxiliary RTTs (bloom blur, shadow/env buffers, e.g. COD3 0x150/0x190/0x1B0):
        //   - Display backbuffers (0x00, 0x70 for 512x448, 0x8C for 640x448, and any presented DISPFB) stay full scale.
        //   - <=256x256 (fbw<=4) Gaussian bloom blur RTTs -> cap at 2x (512x512).
        //   - Larger auxiliary RTTs (>256px) -> cap at 3x (1920x1344, >1080p) cutting 4K aux fill 4x!
        const bool is_disp = (fbp == cur_disp_fbp) || (fbp == 0u) || (fbp == 0x70u) || (fbp == 0x8Cu) ||
                             (fbp < GS_NUM_PAGES && known_disp_fbp[fbp]);
        if (!is_disp && s > 2u) {
            return 2u; // Cap non-display auxiliary RTTs (bloom, shadow, env) at 2x to cut 4K aux fill 2.25x-9x!
        }
        return s;
    }

    bool build_samplers() {
        const int raw_aniso = std::clamp(cfg.anisotropy, 1, 16);
        const NSUInteger aniso = static_cast<NSUInteger>(raw_aniso);
        for (int wu = 0; wu < 2; ++wu) {
            for (int wv = 0; wv < 2; ++wv) {
                MTLSamplerDescriptor* sd = [[MTLSamplerDescriptor alloc] init];
                sd.sAddressMode  = wu ? MTLSamplerAddressModeClampToEdge : MTLSamplerAddressModeRepeat;
                sd.tAddressMode  = wv ? MTLSamplerAddressModeClampToEdge : MTLSamplerAddressModeRepeat;
                sd.minFilter     = MTLSamplerMinMagFilterLinear;
                sd.magFilter     = MTLSamplerMinMagFilterLinear;
                sd.mipFilter     = MTLSamplerMipFilterLinear;
                sd.maxAnisotropy = aniso;
                samp_aniso[wu][wv] = [device newSamplerStateWithDescriptor:sd];

                sd.maxAnisotropy = 1;
                samp_lin[wu][wv] = [device newSamplerStateWithDescriptor:sd];
                if (!samp_aniso[wu][wv] || !samp_lin[wu][wv]) return false;
            }
        }
        {
            MTLSamplerDescriptor* sd = [[MTLSamplerDescriptor alloc] init];
            sd.sAddressMode  = MTLSamplerAddressModeClampToEdge;
            sd.tAddressMode  = MTLSamplerAddressModeClampToEdge;
            sd.minFilter     = MTLSamplerMinMagFilterNearest;
            sd.magFilter     = MTLSamplerMinMagFilterNearest;
            sd.mipFilter     = MTLSamplerMipFilterNearest;
            sd.maxAnisotropy = 1;
            samp_near = [device newSamplerStateWithDescriptor:sd];
        }
        {
            MTLSamplerDescriptor* sd = [[MTLSamplerDescriptor alloc] init];
            sd.sAddressMode  = MTLSamplerAddressModeClampToEdge;
            sd.tAddressMode  = MTLSamplerAddressModeClampToEdge;
            sd.minFilter     = MTLSamplerMinMagFilterLinear;
            sd.magFilter     = MTLSamplerMinMagFilterLinear;
            sd.mipFilter     = MTLSamplerMipFilterNotMipmapped;
            sd.maxAnisotropy = 1;
            samp_present = [device newSamplerStateWithDescriptor:sd];
        }
        return samp_near != nil && samp_present != nil;
    }

    id<MTLRenderPipelineState> compile_pso(MTLRenderPipelineDescriptor* desc) {
        if (archive) {
            desc.binaryArchives = @[archive];
        }
        NSError* err = nil;
        id<MTLRenderPipelineState> pso = [device newRenderPipelineStateWithDescriptor:desc error:&err];
        if (!pso) {
            log_msg(LogLevel::Error, "metal", "PSO compile failed: %s",
                    err ? err.localizedDescription.UTF8String : "unknown");
            return nil;
        }
        {
            std::lock_guard<std::mutex> lk(stats_mtx);
            ++stats.pso_compiles;
        }
        if (archive) {
            NSError* aerr = nil;
            [archive addRenderPipelineFunctionsWithDescriptor:desc error:&aerr];
        }
        return pso;
    }

    id<MTLRenderPipelineState> build_scene_pso(uint8_t kind, uint8_t wm_idx, bool has_depth) {
        if (kind >= kScenePsoCount || wm_idx >= kWriteMaskCount || !fn_vs_gs || !fn_fs_scene[kind]) return nil;
        MTLRenderPipelineDescriptor* pd = [[MTLRenderPipelineDescriptor alloc] init];
        pd.vertexFunction = fn_vs_gs;
        pd.fragmentFunction = fn_fs_scene[kind];
        pd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        static constexpr MTLColorWriteMask kMasks[kWriteMaskCount] = {
            MTLColorWriteMaskAll,
            MTLColorWriteMaskRed | MTLColorWriteMaskGreen | MTLColorWriteMaskBlue,
            MTLColorWriteMaskAlpha,
            MTLColorWriteMaskNone,
        };
        pd.colorAttachments[0].writeMask = kMasks[wm_idx];

        const bool is_add = (kind == 3 || kind == 4);
        const bool is_alp = (kind == 5 || kind == 6 || kind == 12);
        const bool is_sub = (kind == 7 || kind == 8);
        const bool is_rsub_scale = (kind == 10 || kind == 11);
        const bool blend_en = is_add || is_alp || is_sub || is_rsub_scale;
        pd.colorAttachments[0].blendingEnabled = blend_en ? YES : NO;
        if (blend_en) {
            pd.colorAttachments[0].rgbBlendOperation = (is_sub || is_rsub_scale)
                ? MTLBlendOperationReverseSubtract : MTLBlendOperationAdd;
            pd.colorAttachments[0].sourceRGBBlendFactor = (is_alp || is_rsub_scale)
                ? MTLBlendFactorSource1Alpha : MTLBlendFactorOne;
            pd.colorAttachments[0].destinationRGBBlendFactor = is_alp
                ? MTLBlendFactorOneMinusSource1Alpha
                : (is_rsub_scale ? MTLBlendFactorSource1Alpha : MTLBlendFactorOne);
            pd.colorAttachments[0].alphaBlendOperation = MTLBlendOperationAdd;
            pd.colorAttachments[0].sourceAlphaBlendFactor = MTLBlendFactorOne;
            pd.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorZero;
        }
        pd.depthAttachmentPixelFormat = has_depth ? MTLPixelFormatDepth32Float : MTLPixelFormatInvalid;
        return compile_pso(pd);
    }

    id<MTLRenderPipelineState> get_scene_pso(uint8_t kind, uint8_t wm_idx, bool has_depth) {
        const uint8_t k = (kind < kScenePsoCount) ? kind : 2u;
        const uint8_t w = (wm_idx < kWriteMaskCount) ? wm_idx : 0u;
        const int d = has_depth ? 1 : 0;
        if (!pso_scene[k][w][d]) {
            pso_scene[k][w][d] = build_scene_pso(k, w, has_depth);
        }
        return pso_scene[k][w][d];
    }

    id<MTLRenderPipelineState> build_scene_mrt_pso(uint8_t mrt_kind, uint8_t wm_idx, bool zwrite_c1) {
        if (mrt_kind >= kSceneMrtPsoCount || wm_idx >= kWriteMaskCount || !fn_vs_gs || !fn_fs_scene_mrt[mrt_kind]) return nil;
        MTLRenderPipelineDescriptor* pd = [[MTLRenderPipelineDescriptor alloc] init];
        pd.vertexFunction = fn_vs_gs;
        pd.fragmentFunction = fn_fs_scene_mrt[mrt_kind];
        pd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        static constexpr MTLColorWriteMask kMasks[kWriteMaskCount] = {
            MTLColorWriteMaskAll,
            MTLColorWriteMaskRed | MTLColorWriteMaskGreen | MTLColorWriteMaskBlue,
            MTLColorWriteMaskAlpha,
            MTLColorWriteMaskNone,
        };
        pd.colorAttachments[0].writeMask = kMasks[wm_idx];
        const bool is_add = (mrt_kind == 3 || mrt_kind == 4);
        const bool is_sub = (mrt_kind == 5 || mrt_kind == 6);
        const bool is_ss_alp = (mrt_kind == 10 || mrt_kind == 11 || mrt_kind == 14 || mrt_kind == 15);
        const bool is_ss_rsub = (mrt_kind == 12 || mrt_kind == 13 || mrt_kind == 16 || mrt_kind == 17);
        const bool blend_en = is_add || is_sub || is_ss_alp || is_ss_rsub;
        pd.colorAttachments[0].blendingEnabled = blend_en ? YES : NO;
        if (blend_en) {
            pd.colorAttachments[0].rgbBlendOperation = (is_sub || is_ss_rsub)
                ? MTLBlendOperationReverseSubtract : MTLBlendOperationAdd;
            pd.colorAttachments[0].sourceRGBBlendFactor = (is_ss_alp || is_ss_rsub)
                ? MTLBlendFactorSourceAlpha : MTLBlendFactorOne;
            pd.colorAttachments[0].destinationRGBBlendFactor = is_ss_alp
                ? MTLBlendFactorOneMinusSourceAlpha
                : (is_ss_rsub ? MTLBlendFactorSourceAlpha : MTLBlendFactorOne);
            pd.colorAttachments[0].alphaBlendOperation = MTLBlendOperationAdd;
            pd.colorAttachments[0].sourceAlphaBlendFactor = MTLBlendFactorOne;
            pd.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorZero;
        }
        pd.colorAttachments[1].pixelFormat = MTLPixelFormatR32Float;
        pd.colorAttachments[1].blendingEnabled = NO;
        pd.colorAttachments[1].writeMask = zwrite_c1 ? MTLColorWriteMaskRed : MTLColorWriteMaskNone;
        pd.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
        return compile_pso(pd);
    }

    // Maps any RecordedDraw::pso_kind into MRT-legal in-tile PSO:
    //   - When alpha_dead_or_masked is true (wm_idx==1 OR RT.a provably dead before fog),
    //     Dual-Source 5/6/10/11 execute on Apple Silicon's FIXED-FUNCTION SINGLE-SOURCE HW BLENDER
    //     (SourceAlpha/OneMinusSourceAlpha, writeMask=RGB -> ZERO Tile-SRAM interlock, 100% MRT-legal!).
    //   - Otherwise falls back to Tile-SRAM prog blend (MRT-legal).
    id<MTLRenderPipelineState> get_scene_mrt_pso(uint8_t pso_kind, uint8_t wm_idx, bool zwrite_c1,
                                                 bool alpha_dead = false, uint8_t fast_3d = 0u) {
        uint8_t mk = 2u;
        uint8_t mw = (wm_idx < kWriteMaskCount) ? wm_idx : 0u;
        bool zw = zwrite_c1;
        const bool can_ss = (mw == 1u) || (alpha_dead && mw == 0u);
        switch (pso_kind) {
            case 0u:  mk = 0u; break; // opaque
            case 1u:  mk = 1u; break; // atest
            case 2u:  mk = 2u; mw = 0u; break; // prog blend
            case 3u:  mk = 3u; break; // hw add
            case 4u:  mk = 4u; break; // hw add atest
            case 5u:
                if (can_ss) {
                    mk = (fast_3d == 1u) ? 14u : ((fast_3d == 2u) ? 15u : 10u);
                    mw = 1u;
                } else {
                    mk = 7u; mw = 0u;
                }
                break;
            case 6u:
                if (can_ss) { mk = 11u; mw = 1u; }
                else        { mk = 2u; mw = 0u; }
                break;
            case 7u:  mk = 5u; break; // hw revsub
            case 8u:  mk = 6u; break; // hw revsub atest
            case 9u:  mk = 7u; mw = 0u; break; // prog blend earlyz
            case 10u:
                if (can_ss) {
                    mk = (fast_3d == 1u) ? 16u : ((fast_3d == 2u) ? 17u : 12u);
                    mw = 1u;
                } else {
                    mk = 7u; mw = 0u;
                }
                break;
            case 11u:
                if (can_ss) { mk = 13u; mw = 1u; }
                else        { mk = 2u; mw = 0u; }
                break;
            case 12u:
            case 13u: mk = 9u; mw = 0u; zw = false; break; // in-tile depth-fog!
            case 14u: mk = 8u; break; // specialized 3D opaque mod aniso
            default:  mk = 2u; mw = 0u; break;
        }
        const int zi = zw ? 1 : 0;
        if (!pso_scene_mrt[mk][mw][zi]) {
            pso_scene_mrt[mk][mw][zi] = build_scene_mrt_pso(mk, mw, zw);
        }
        return pso_scene_mrt[mk][mw][zi];
    }

    id<MTLTexture> ensure_tile_z_tex(uint32_t w, uint32_t h) {
        if (tile_z_tex && tile_z_w == w && tile_z_h == h) return tile_z_tex;
        MTLTextureDescriptor* td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Float
                                                                                      width:w
                                                                                     height:h
                                                                                  mipmapped:NO];
        td.storageMode = MTLStorageModeMemoryless;
        td.usage = MTLTextureUsageRenderTarget;
        tile_z_tex = [device newTextureWithDescriptor:td];
        tile_z_w = w;
        tile_z_h = h;
        return tile_z_tex;
    }

    id<MTLTexture> ensure_depth_memless_tex(uint32_t w, uint32_t h) {
        if (depth_memless_tex && depth_memless_w == w && depth_memless_h == h) return depth_memless_tex;
        MTLTextureDescriptor* td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float
                                                                                      width:w
                                                                                     height:h
                                                                                  mipmapped:NO];
        td.storageMode = MTLStorageModeMemoryless;
        td.usage = MTLTextureUsageRenderTarget;
        depth_memless_tex = [device newTextureWithDescriptor:td];
        depth_memless_w = w;
        depth_memless_h = h;
        return depth_memless_tex;
    }

    bool build_pipelines() {
        @autoreleasepool {
            NSError* err = nil;
            NSString* src = [[NSString alloc] initWithBytes:kCod3MetalShadersSource
                                                     length:kCod3MetalShadersLength
                                                   encoding:NSUTF8StringEncoding];
            MTLCompileOptions* opts = [[MTLCompileOptions alloc] init];
            if (@available(macOS 15.0, *)) {
                opts.mathMode = MTLMathModeFast;
            } else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
                opts.fastMathEnabled = YES;
#pragma clang diagnostic pop
            }
            library = [device newLibraryWithSource:src options:opts error:&err];
            if (!library) {
                log_msg(LogLevel::Error, "metal", "Metal shader compile failed: %s",
                        err ? err.localizedDescription.UTF8String : "unknown");
                return false;
            }

            // Open or create persistent MTLBinaryArchive cache if cache_dir provided
            if (!cfg.cache_dir.empty()) {
                std::error_code ec;
                std::filesystem::create_directories(cfg.cache_dir, ec);
                const uint64_t sh = hash_bytes(kCod3MetalShadersSource, kCod3MetalShadersLength);
                const char* dev_name = device.name ? device.name.UTF8String : "apple";
                const uint64_t dh = hash_bytes(dev_name, std::strlen(dev_name), sh);
                char fname[64];
                std::snprintf(fname, sizeof(fname), "cod3_pso_v10_%016llx.metallib",
                              static_cast<unsigned long long>(dh));
                archive_path = (std::filesystem::path(cfg.cache_dir) / fname).string();
                NSURL* url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:archive_path.c_str()]];
                MTLBinaryArchiveDescriptor* ad = [[MTLBinaryArchiveDescriptor alloc] init];
                if (std::filesystem::exists(archive_path, ec)) {
                    ad.url = url;
                }
                NSError* aerr = nil;
                archive = [device newBinaryArchiveWithDescriptor:ad error:&aerr];
                if (!archive) {
                    ad.url = nil;
                    archive = [device newBinaryArchiveWithDescriptor:ad error:&aerr];
                }
            }

            fn_vs_gs = [library newFunctionWithName:@"gs_vs"];
            id<MTLFunction> fs_opaque       = [library newFunctionWithName:@"gs_fs_opaque"];
            id<MTLFunction> fs_opaque_3d    = [library newFunctionWithName:@"gs_fs_opaque_3d_mod"];
            id<MTLFunction> fs_atest        = [library newFunctionWithName:@"gs_fs_atest"];
            id<MTLFunction> fs_blend        = [library newFunctionWithName:@"gs_fs_prog_blend"];
            id<MTLFunction> fs_blend_ez     = [library newFunctionWithName:@"gs_fs_prog_blend_earlyz"];
            id<MTLFunction> fs_hw_add       = [library newFunctionWithName:@"gs_fs_hw_add"];
            id<MTLFunction> fs_hw_add_at    = [library newFunctionWithName:@"gs_fs_hw_add_atest"];
            id<MTLFunction> fs_hw_alpha     = [library newFunctionWithName:@"gs_fs_hw_alpha"];
            id<MTLFunction> fs_hw_alpha_at  = [library newFunctionWithName:@"gs_fs_hw_alpha_atest"];
            id<MTLFunction> fs_depth_fog    = [library newFunctionWithName:@"gs_fs_depth_fog_hw_alpha"];
            id<MTLFunction> fs_depth_fog_pr = [library newFunctionWithName:@"gs_fs_depth_fog_prog"];
            id<MTLFunction> fs_mrt_opaque   = [library newFunctionWithName:@"gs_fs_opaque_mrt"];
            id<MTLFunction> fs_mrt_op3d     = [library newFunctionWithName:@"gs_fs_opaque_3d_mod_mrt"];
            id<MTLFunction> fs_mrt_atest    = [library newFunctionWithName:@"gs_fs_atest_mrt"];
            id<MTLFunction> fs_mrt_blend    = [library newFunctionWithName:@"gs_fs_prog_blend_mrt"];
            id<MTLFunction> fs_mrt_blend_ez = [library newFunctionWithName:@"gs_fs_prog_blend_earlyz_mrt"];
            id<MTLFunction> fs_mrt_add      = [library newFunctionWithName:@"gs_fs_hw_add_mrt"];
            id<MTLFunction> fs_mrt_add_at   = [library newFunctionWithName:@"gs_fs_hw_add_atest_mrt"];
            id<MTLFunction> fs_mrt_ss_alp   = [library newFunctionWithName:@"gs_fs_hw_alpha_ss_mrt"];
            id<MTLFunction> fs_mrt_ss_alpat = [library newFunctionWithName:@"gs_fs_hw_alpha_ss_atest_mrt"];
            id<MTLFunction> fs_mrt_ss_3d    = [library newFunctionWithName:@"gs_fs_hw_alpha_3d_mod_ss_mrt"];
            id<MTLFunction> fs_mrt_ss_3dlin = [library newFunctionWithName:@"gs_fs_hw_alpha_3d_mod_lin_ss_mrt"];
            id<MTLFunction> fs_mrt_dfog     = [library newFunctionWithName:@"gs_fs_depth_fog_intile"];
            id<MTLFunction> vs_present      = [library newFunctionWithName:@"present_vs"];
            id<MTLFunction> fs_present      = [library newFunctionWithName:@"present_fs"];
            id<MTLFunction> fs_overlay      = [library newFunctionWithName:@"overlay_fs"];
            id<MTLFunction> fs_d2a          = [library newFunctionWithName:@"depth_to_alpha_fs"];
            if (!fn_vs_gs || !fs_opaque || !fs_opaque_3d || !fs_atest || !fs_blend || !fs_blend_ez ||
                !fs_hw_add || !fs_hw_add_at || !fs_hw_alpha || !fs_hw_alpha_at ||
                !fs_depth_fog || !fs_depth_fog_pr ||
                !fs_mrt_opaque || !fs_mrt_op3d || !fs_mrt_atest || !fs_mrt_blend ||
                !fs_mrt_blend_ez || !fs_mrt_add || !fs_mrt_add_at ||
                !fs_mrt_ss_alp || !fs_mrt_ss_alpat || !fs_mrt_ss_3d || !fs_mrt_ss_3dlin || !fs_mrt_dfog ||
                !vs_present || !fs_present || !fs_overlay || !fs_d2a) {
                log_msg(LogLevel::Error, "metal", "Missing Metal shader entry point");
                return false;
            }

            fn_fs_scene[0]  = fs_opaque;
            fn_fs_scene[1]  = fs_atest;
            fn_fs_scene[2]  = fs_blend;
            fn_fs_scene[3]  = fs_hw_add;
            fn_fs_scene[4]  = fs_hw_add_at;
            fn_fs_scene[5]  = fs_hw_alpha;
            fn_fs_scene[6]  = fs_hw_alpha_at;
            fn_fs_scene[7]  = fs_hw_add;
            fn_fs_scene[8]  = fs_hw_add_at;
            fn_fs_scene[9]  = fs_blend_ez;
            fn_fs_scene[10] = fs_hw_alpha;
            fn_fs_scene[11] = fs_hw_alpha_at;
            fn_fs_scene[12] = fs_depth_fog;
            fn_fs_scene[13] = fs_depth_fog_pr;
            fn_fs_scene[14] = fs_opaque_3d;

            fn_fs_scene_mrt[0]  = fs_mrt_opaque;
            fn_fs_scene_mrt[1]  = fs_mrt_atest;
            fn_fs_scene_mrt[2]  = fs_mrt_blend;
            fn_fs_scene_mrt[3]  = fs_mrt_add;
            fn_fs_scene_mrt[4]  = fs_mrt_add_at;
            fn_fs_scene_mrt[5]  = fs_mrt_add;
            fn_fs_scene_mrt[6]  = fs_mrt_add_at;
            fn_fs_scene_mrt[7]  = fs_mrt_blend_ez;
            fn_fs_scene_mrt[8]  = fs_mrt_op3d;
            fn_fs_scene_mrt[9]  = fs_mrt_dfog;
            fn_fs_scene_mrt[10] = fs_mrt_ss_alp;
            fn_fs_scene_mrt[11] = fs_mrt_ss_alpat;
            fn_fs_scene_mrt[12] = fs_mrt_ss_alp;
            fn_fs_scene_mrt[13] = fs_mrt_ss_alpat;
            fn_fs_scene_mrt[14] = fs_mrt_ss_3d;
            fn_fs_scene_mrt[15] = fs_mrt_ss_3dlin;
            fn_fs_scene_mrt[16] = fs_mrt_ss_3d;
            fn_fs_scene_mrt[17] = fs_mrt_ss_3dlin;

            // Pre-compile hot scene PSOs into MTLBinaryArchive (rare combos lazy-compile on demand)
            for (int k = 0; k < 12; ++k) {
                if (!get_scene_pso(static_cast<uint8_t>(k), 0, true)) return false;
            }
            if (!get_scene_pso(14, 0, true)) return false;
            // Hot RGB-only writeMask (fbmsk=0xFF000000: COD3 opaque/blended 3D + RevSub-Scale + PSMT8H fog!)
            for (uint8_t k : {0u, 1u, 3u, 4u, 5u, 6u, 7u, 8u, 10u, 11u, 14u}) {
                if (!get_scene_pso(k, 1, true)) return false;
            }
            // Hot in-tile fused Pass 3+5 MRT PSOs (incl. single-source HW Alpha & RevSub-Scale 3D fast paths!)
            for (uint8_t k : {0u, 1u, 3u, 14u}) {
                if (!get_scene_mrt_pso(k, 0u, true)) return false;
            }
            if (!get_scene_mrt_pso(14u, 1u, true) || !get_scene_mrt_pso(0u, 1u, true) ||
                !get_scene_mrt_pso(1u, 1u, true) || !get_scene_mrt_pso(2u, 0u, false) ||
                !get_scene_mrt_pso(5u, 0u, false, true, 0u) || !get_scene_mrt_pso(5u, 0u, false, true, 1u) ||
                !get_scene_mrt_pso(5u, 0u, false, true, 2u) || !get_scene_mrt_pso(10u, 0u, false, true, 0u) ||
                !get_scene_mrt_pso(10u, 0u, false, true, 2u) || !get_scene_mrt_pso(12u, 0u, false)) {
                return false;
            }
            // Hot depthless passes (HUD / 2D / fused Pass 4+5 depth-fog with ztst=ALWAYS, zwrite=0)
            for (uint8_t k : {0u, 1u, 3u, 5u, 9u, 12u, 13u}) {
                if (!get_scene_pso(k, 0, false)) return false;
            }
            for (uint8_t k : {0u, 5u, 12u}) {
                if (!get_scene_pso(k, 1, false)) return false;
            }

            {
                MTLRenderPipelineDescriptor* pd = [[MTLRenderPipelineDescriptor alloc] init];
                pd.vertexFunction = vs_present;
                pd.fragmentFunction = fs_d2a;
                pd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
                pd.colorAttachments[0].writeMask = MTLColorWriteMaskAlpha;
                pd.colorAttachments[0].blendingEnabled = NO;
                pd.depthAttachmentPixelFormat = MTLPixelFormatInvalid;
                pso_depth_to_alpha = compile_pso(pd);
                if (!pso_depth_to_alpha) return false;
            }
            {
                MTLRenderPipelineDescriptor* pd = [[MTLRenderPipelineDescriptor alloc] init];
                pd.vertexFunction = vs_present;
                pd.fragmentFunction = fs_d2a;
                pd.colorAttachments[0].pixelFormat = MTLPixelFormatR8Unorm;
                pd.colorAttachments[0].writeMask = MTLColorWriteMaskRed;
                pd.colorAttachments[0].blendingEnabled = NO;
                pd.depthAttachmentPixelFormat = MTLPixelFormatInvalid;
                pso_depth_to_r8 = compile_pso(pd);
                if (!pso_depth_to_r8) return false;
            }

            // Present PSOs (BGRA8 for CAMetalLayer, RGBA8 for headless PNG/readback)
            auto make_present_pso = [&](MTLPixelFormat fmt, id<MTLFunction> fn, bool alpha_blend) {
                MTLRenderPipelineDescriptor* pd = [[MTLRenderPipelineDescriptor alloc] init];
                pd.vertexFunction = vs_present;
                pd.fragmentFunction = fn;
                pd.colorAttachments[0].pixelFormat = fmt;
                if (alpha_blend) {
                    pd.colorAttachments[0].blendingEnabled = YES;
                    pd.colorAttachments[0].rgbBlendOperation = MTLBlendOperationAdd;
                    pd.colorAttachments[0].alphaBlendOperation = MTLBlendOperationAdd;
                    pd.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
                    pd.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
                    pd.colorAttachments[0].sourceAlphaBlendFactor = MTLBlendFactorOne;
                    pd.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
                }
                return compile_pso(pd);
            };
            pso_present_bgra = make_present_pso(MTLPixelFormatBGRA8Unorm, fs_present, false);
            pso_present_rgba = make_present_pso(MTLPixelFormatRGBA8Unorm, fs_present, false);
            pso_overlay_bgra = make_present_pso(MTLPixelFormatBGRA8Unorm, fs_overlay, true);
            pso_overlay_rgba = make_present_pso(MTLPixelFormatRGBA8Unorm, fs_overlay, true);
            if (!pso_present_bgra || !pso_present_rgba || !pso_overlay_bgra || !pso_overlay_rgba) return false;

            // Persist MTLBinaryArchive atomically (temp file + rename) so SIGTERM/crash never corrupts cache!
            if (archive && !archive_path.empty()) {
                const std::string tmp_path = archive_path + ".tmp." + std::to_string(static_cast<long>(getpid()));
                NSURL* tmp_url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:tmp_path.c_str()]];
                NSError* serr = nil;
                std::error_code ec;
                if ([archive serializeToURL:tmp_url error:&serr]) {
                    std::filesystem::rename(tmp_path, archive_path, ec);
                    if (ec) std::filesystem::remove(tmp_path, ec);
                } else {
                    std::filesystem::remove(tmp_path, ec);
                }
            }

            // Depth-stencil states for all 4 PS2 ZTST modes x ZMSK (Reverse-Z: 1=near, 0=far)
            const MTLCompareFunction kCmp[4] = {
                MTLCompareFunctionNever,
                MTLCompareFunctionAlways,
                MTLCompareFunctionGreaterEqual,
                MTLCompareFunctionGreater,
            };
            for (int zt = 0; zt < 4; ++zt) {
                for (int zw = 0; zw < 2; ++zw) {
                    MTLDepthStencilDescriptor* dd = [[MTLDepthStencilDescriptor alloc] init];
                    dd.depthCompareFunction = kCmp[zt];
                    dd.depthWriteEnabled = (zw != 0) ? YES : NO;
                    dss[zt][zw] = [device newDepthStencilStateWithDescriptor:dd];
                    if (!dss[zt][zw]) return false;
                }
            }

            // 1x1 opaque white fallback texture
            MTLTextureDescriptor* wd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                          width:1
                                                                                         height:1
                                                                                      mipmapped:NO];
            wd.storageMode = MTLStorageModeShared;
            wd.usage = MTLTextureUsageShaderRead;
            white_tex = [device newTextureWithDescriptor:wd];
            uint32_t white_px = 0x80FFFFFFu; // R=255, G=255, B=255, A=0x80 (PS2 1.0 alpha)
            [white_tex replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:&white_px bytesPerRow:4];

            return build_samplers();
        }
    }

    void ensure_offscreen(uint32_t w, uint32_t h) {
        w = std::clamp(w, 1u, 8192u);
        h = std::clamp(h, 1u, 8192u);
        if (offscreen_tex && offscreen_w == w && offscreen_h == h) return;
        MTLTextureDescriptor* td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                      width:w
                                                                                     height:h
                                                                                  mipmapped:NO];
        td.storageMode = MTLStorageModePrivate;
        td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        offscreen_tex = [device newTextureWithDescriptor:td];
        offscreen_w = w;
        offscreen_h = h;
    }

    id<MTLTexture> encode_metalfx_upscale(id<MTLCommandBuffer> cb, id<MTLTexture> src_tex,
                                          uint32_t active_sw, uint32_t active_sh,
                                          uint32_t out_w, uint32_t out_h) {
        if (!metalfx_enabled.load(std::memory_order_acquire) || !device || !cb || !src_tex) return nil;
        if (active_sw < 32u || active_sh < 32u || out_w < active_sw || out_h < active_sh ||
            (out_w == active_sw && out_h == active_sh)) return nil;
        if (out_w > 8192u || out_h > 8192u || out_w > active_sw * 4u || out_h > active_sh * 4u) return nil;
        if (static_cast<uint32_t>(src_tex.width) < active_sw || static_cast<uint32_t>(src_tex.height) < active_sh) return nil;
        if (@available(macOS 13.0, *)) {
            if (![MTLFXSpatialScalerDescriptor supportsDevice:device]) return nil;
            if (!metalfx_scaler || !metalfx_out_tex ||
                metalfx_in_w != active_sw || metalfx_in_h != active_sh ||
                metalfx_out_w != out_w || metalfx_out_h != out_h) {
                MTLFXSpatialScalerDescriptor* sd = [[MTLFXSpatialScalerDescriptor alloc] init];
                sd.inputWidth = active_sw;
                sd.inputHeight = active_sh;
                sd.outputWidth = out_w;
                sd.outputHeight = out_h;
                sd.colorTextureFormat = src_tex.pixelFormat;
                sd.outputTextureFormat = MTLPixelFormatRGBA8Unorm;
                sd.colorProcessingMode = MTLFXSpatialScalerColorProcessingModePerceptual;
                id<MTLFXSpatialScaler> sc = [sd newSpatialScalerWithDevice:device];
                if (!sc) {
                    metalfx_scaler = nil;
                    metalfx_out_tex = nil;
                    return nil;
                }
                MTLTextureDescriptor* td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                              width:out_w
                                                                                             height:out_h
                                                                                          mipmapped:NO];
                td.storageMode = MTLStorageModePrivate;
                td.usage = sc.outputTextureUsage | MTLTextureUsageShaderRead;
                id<MTLTexture> otex = [device newTextureWithDescriptor:td];
                if (!otex) {
                    metalfx_scaler = nil;
                    metalfx_out_tex = nil;
                    return nil;
                }
                metalfx_scaler = sc;
                metalfx_out_tex = otex;
                metalfx_in_w = active_sw;
                metalfx_in_h = active_sh;
                metalfx_out_w = out_w;
                metalfx_out_h = out_h;
            }
            id<MTLFXSpatialScaler> sc = (id<MTLFXSpatialScaler>)metalfx_scaler;
            sc.colorTexture = src_tex;
            sc.inputContentWidth = active_sw;
            sc.inputContentHeight = active_sh;
            sc.outputTexture = metalfx_out_tex;
            [sc encodeToCommandBuffer:cb];
            return metalfx_out_tex;
        }
        return nil;
    }

    void ensure_alpha_idx_tex(RtEntry& rt) {
        if (rt.alpha_idx_tex &&
            rt.alpha_idx_tex.width == rt.scaled_w &&
            rt.alpha_idx_tex.height == rt.scaled_h) return;
        MTLTextureDescriptor* td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm
                                                                                      width:rt.scaled_w
                                                                                     height:rt.scaled_h
                                                                                  mipmapped:NO];
        td.storageMode = MTLStorageModePrivate;
        td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        rt.alpha_idx_tex = [device newTextureWithDescriptor:td];
    }

    void ensure_ring_vbuf(RingSlot& slot, size_t need_bytes, size_t preserve_bytes) {
        if (slot.vbuf && slot.vcap >= need_bytes) return;
        const size_t new_cap = std::max<size_t>(std::max<size_t>(need_bytes, slot.vcap ? slot.vcap * 2u : 0u),
                                                262144u * sizeof(GsGpuVertex)); // 12 MiB initial -> 0 reallocs!
        // Use cache-coherent Shared (default cache) on Apple Silicon UMA: full-speed direct writes AND fast L1 reads!
        id<MTLBuffer> nb = [device newBufferWithLength:new_cap options:MTLResourceStorageModeShared];
        if (!nb) return;
        if (preserve_bytes > 0 && slot.vbuf && slot.vbuf.contents) {
            std::memcpy(nb.contents, slot.vbuf.contents, preserve_bytes);
        }
        slot.vbuf = nb;
        slot.vcap = new_cap;
    }

    bool acquire_active_slot() {
        if (slot_acquired) return true;
        dispatch_semaphore_wait(in_flight_sem, DISPATCH_TIME_FOREVER);
        RingSlot& slot = ring[ring_idx];
        // GPU is 100% done with this ring slot -> safely recycle retired textures back to tex_pool!
        recycle_retired_texs(slot.retired_texs);
        slot.retired_texs.swap(pending_retired_texs);
        ++cur_frame_id;
        ensure_ring_vbuf(slot, 262144u * sizeof(GsGpuVertex), 0u);
        active_vert_count = 0;
        active_vert_cap   = slot.vbuf ? (slot.vcap / sizeof(GsGpuVertex)) : 0u;
        active_vptr       = slot.vbuf ? static_cast<GsGpuVertex*>(slot.vbuf.contents) : nullptr;
        slot_acquired     = true;
        return active_vptr != nullptr;
    }

    GsGpuVertex* alloc_active_verts(size_t add_count, uint32_t& out_first) {
        if (!slot_acquired && !acquire_active_slot()) return nullptr;
        const size_t need = active_vert_count + add_count;
        if (need > active_vert_cap || !active_vptr) {
            RingSlot& slot = ring[ring_idx];
            ensure_ring_vbuf(slot, need * sizeof(GsGpuVertex), active_vert_count * sizeof(GsGpuVertex));
            active_vert_cap = slot.vbuf ? (slot.vcap / sizeof(GsGpuVertex)) : 0u;
            active_vptr     = slot.vbuf ? static_cast<GsGpuVertex*>(slot.vbuf.contents) : nullptr;
            if (need > active_vert_cap || !active_vptr) return nullptr;
        }
        out_first = static_cast<uint32_t>(active_vert_count);
        GsGpuVertex* dst = active_vptr + active_vert_count;
        active_vert_count = need;
        return dst;
    }

    void ensure_ring_slot(RingSlot& slot, size_t vbytes, size_t ubytes, size_t sbytes) {
        const MTLResourceOptions opts = MTLResourceStorageModeShared | MTLResourceCPUCacheModeWriteCombined;
        if (!slot.vbuf || slot.vcap < vbytes) {
            ensure_ring_vbuf(slot, std::max<size_t>(vbytes, 64u), 0u);
        }
        if (!slot.ubuf || slot.ucap < ubytes) {
            slot.ucap = std::max<size_t>(ubytes, 64u * 1024u);
            slot.ubuf = [device newBufferWithLength:slot.ucap options:opts];
        }
        if (sbytes > 0 && (!slot.staging || slot.scap < sbytes)) {
            slot.scap = std::max<size_t>(sbytes, 2u * 1024u * 1024u);
            slot.staging = [device newBufferWithLength:slot.scap options:opts];
        }
    }

    RtEntry& get_or_create_rt(uint32_t fbp, uint32_t fbw, GsPsm fpsm, uint32_t native_w, uint32_t native_h,
                              uint32_t cur_disp_fbp = 0xFFFFFFFFu) {
        const uint32_t nw = std::clamp(native_w, 64u, 2048u);
        const uint32_t nh = std::clamp(native_h, 64u, 2048u);
        const uint32_t rscale = effective_rt_scale(fbp, fbw, nw, nh, cur_disp_fbp);
        const uint32_t sw = std::min<uint32_t>(nw * rscale, kMaxRtDim);
        uint32_t sh = std::min<uint32_t>(nh * rscale, kMaxRtDim);
        // At 6x Native 4K, cap RT height at display/2160p so 640x448 renders at exact 3840x2160
        // instead of over-rendering 3840x2688 (+24.5% wasted pixels!).
        if (rscale >= 6u) {
            const uint32_t max_4k_h = std::max<uint32_t>(2160u, cfg.output_height);
            if (sh > max_4k_h) sh = max_4k_h;
        }

        RtEntry& rt = (fbp < GS_NUM_PAGES && rt_by_fbp[fbp]) ? *rt_by_fbp[fbp] : rt_pool[fbp];
        if (fbp < GS_NUM_PAGES) rt_by_fbp[fbp] = &rt;
        const bool fbw_shrunk = rt.color_tex && (rt.fbw != fbw) && (sw < rt.scaled_w || sh < rt.scaled_h);
        if (!rt.color_tex || rt.scaled_w < sw || rt.scaled_h < sh || fbw_shrunk) {
            const uint32_t alloc_w = fbw_shrunk ? sw : std::max(rt.scaled_w, sw);
            const uint32_t alloc_h = fbw_shrunk ? sh : std::max(rt.scaled_h, sh);
            MTLTextureDescriptor* td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                          width:alloc_w
                                                                                         height:alloc_h
                                                                                      mipmapped:NO];
            td.storageMode = MTLStorageModePrivate;
            td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
            rt.color_tex = [device newTextureWithDescriptor:td];
            rt.alpha_idx_tex = nil;
            rt.alpha_idx_valid = false;
            rt.fbp = fbp;
            rt.fbw = fbw;
            rt.fpsm = fpsm;
            rt.native_w = nw;
            rt.native_h = nh;
            rt.rt_scale = rscale;
            rt.scaled_w = alloc_w;
            rt.scaled_h = alloc_h;
            rt.initialized = false;
        } else {
            rt.fbw = fbw;
            rt.fpsm = fpsm;
            rt.rt_scale = rscale;
            rt.native_w = std::max(rt.native_w, nw);
            rt.native_h = std::max(rt.native_h, nh);
        }
        const uint32_t page_h  = (rt.fpsm == GsPsm::PSMCT16 || rt.fpsm == GsPsm::PSMCT16S) ? 64u : 32u;
        const uint32_t pages_x = std::max<uint32_t>(1u, rt.fbw ? rt.fbw : ((rt.native_w + 63u) / 64u));
        const uint32_t pages_y = std::max<uint32_t>(1u, (rt.native_h + page_h - 1u) / page_h);
        if (fbp < rt_min_page) rt_min_page = fbp;
        const uint32_t end_p = fbp + pages_x * pages_y;
        if (end_p > rt_max_page_end) rt_max_page_end = end_p;
        return rt;
    }

    DepthEntry& get_or_create_depth(uint32_t zbp, uint32_t fbw, uint32_t sw, uint32_t sh) {
        const uint64_t dkey = (static_cast<uint64_t>(zbp) << 32) |
                              (static_cast<uint64_t>(sw & 0xFFFFu) << 16) |
                              static_cast<uint64_t>(sh & 0xFFFFu);
        auto it = depth_pool.find(dkey);
        if (it != depth_pool.end() && it->second.depth_tex) {
            return it->second;
        }
        // Bound depth_pool against stale (zbp, sw, sh) entries across dynamic RT/scale changes
        if (depth_pool.size() >= 16u) {
            for (auto dit = depth_pool.begin(); dit != depth_pool.end(); ) {
                bool matched_rt = false;
                for (const auto& [rfbp, rt] : rt_pool) {
                    (void)rfbp;
                    if (rt.scaled_w == dit->second.scaled_w && rt.scaled_h == dit->second.scaled_h) {
                        matched_rt = true;
                        break;
                    }
                }
                if (!matched_rt && dit->first != dkey) {
                    dit = depth_pool.erase(dit);
                } else {
                    ++dit;
                }
            }
        }
        DepthEntry& de = depth_pool[dkey];
        if (!de.depth_tex) {
            MTLTextureDescriptor* td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float
                                                                                          width:sw
                                                                                         height:sh
                                                                                      mipmapped:NO];
            td.storageMode = MTLStorageModePrivate;
            td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
            de.depth_tex = [device newTextureWithDescriptor:td];
            de.zbp = zbp;
            de.fbw = fbw;
            de.scaled_w = sw;
            de.scaled_h = sh;
            de.initialized = false;
        }
        return de;
    }

    void recycle_retired_texs(std::vector<RetiredTex>& vec) {
        for (auto& r : vec) {
            if (!r.tex) continue;
            if (tex_pool_bytes + r.bytes <= kMaxTexPoolBytes) {
                tex_pool[r.pool_key].push_back(r.tex);
                tex_pool_bytes += r.bytes;
            }
            r.tex = nil;
        }
        vec.clear();
    }

    id<MTLTexture> acquire_private_tex(uint32_t tw, uint32_t th, uint32_t mip_count, size_t total_bytes) {
        const uint32_t pkey = (tw << 16) | (th << 8) | mip_count;
        auto pit = tex_pool.find(pkey);
        if (pit != tex_pool.end() && !pit->second.empty()) {
            id<MTLTexture> t = pit->second.back();
            pit->second.pop_back();
            tex_pool_bytes -= std::min(tex_pool_bytes, total_bytes);
            return t;
        }
        const uint32_t base_w = 1u << tw;
        const uint32_t base_h = 1u << th;
        MTLTextureDescriptor* td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                      width:base_w
                                                                                     height:base_h
                                                                                  mipmapped:(mip_count > 1u)];
        td.mipmapLevelCount = mip_count;
        td.storageMode = MTLStorageModePrivate;
        td.usage = MTLTextureUsageShaderRead;
        return [device newTextureWithDescriptor:td];
    }

    void evict_tex_cache_if_needed() {
        // True O(1) LRU eviction: pop tail of tex_lru and retire texture to recycling pool!
        bool evicted = false;
        while (!tex_lru.empty() && (tex_cache.size() >= kMaxTexCacheCount || tex_cache_bytes > kMaxTexCacheBytes)) {
            const TexCacheKey victim_key = tex_lru.back();
            tex_lru.pop_back();
            auto it = tex_cache.find(victim_key);
            if (it != tex_cache.end()) {
                tex_cache_bytes -= std::min(tex_cache_bytes, it->second.bytes);
                if (it->second.tex) {
                    pending_retired_texs.push_back(RetiredTex{it->second.tex, it->second.pool_key, it->second.bytes});
                }
                tex_cache.erase(it);
                evicted = true;
            }
        }
        if (evicted) {
            invalidate_fast_bind(true);
        }
    }

    id<MTLTexture> resolve_clut_texture(const Gs& gs, uint16_t clut_snap_id, uint32_t cbp, GsPsm psm, GsPsm cpsm, uint32_t csa,
                                        uint64_t texa, bool& out_alpha_le_128) {
        const bool is_4bit = (psm == GsPsm::PSMT4HL || psm == GsPsm::PSMT4HH);
        const uint32_t n = is_4bit ? 16u : 256u;
        const bool is_16c = (cpsm == GsPsm::PSMCT16 || cpsm == GsPsm::PSMCT16S);
        const bool is_24c = (cpsm == GsPsm::PSMCT24);
        const uint32_t* clut32 = gs.clut_snap_data(clut_snap_id);
        const auto* clut16 = reinterpret_cast<const uint16_t*>(clut32);

        uint32_t pal[256] = {};
        uint32_t max_a = 0;
        for (uint32_t i = 0; i < n; ++i) {
            uint32_t px;
            if (is_16c) {
                const uint32_t slot = is_4bit ? ((csa * 16u + i) & 511u) : (((csa & 16u) ? 256u : 0u) + i);
                px = expand_clut16(clut16[slot], texa);
            } else {
                const uint32_t slot = is_4bit ? (((csa & 15u) * 16u + i) & 255u) : i;
                px = is_24c ? expand_clut24(clut32[slot], texa) : clut32[slot];
            }
            pal[i] = px;
            const uint32_t a = px >> 24;
            if (a > max_a) max_a = a;
        }
        out_alpha_le_128 = (max_a <= 0x80u);

        const uint64_t pal_h = hash_bytes(pal, n * sizeof(uint32_t),
                                          hash_mix(static_cast<uint64_t>(psm), max_a));
        const uint64_t slot_key = (static_cast<uint64_t>(cbp) << 12) |
                                  (static_cast<uint64_t>(psm) << 6) | (csa & 31u);
        auto cit = clut_tex_cache.find(slot_key);
        if (cit != clut_tex_cache.end() && cit->second.pal_hash == pal_h && cit->second.tex) {
            cit->second.last_frame_id = cur_frame_id;
            return cit->second.tex;
        }

        constexpr uint32_t kClutPoolKey = (8u << 16) | (0u << 8) | 1u; // 256x1 mip=1
        constexpr size_t   kClutBytes   = 256u * 4u;
        id<MTLTexture> ctex = nil;
        if (cit != clut_tex_cache.end() && cit->second.tex) {
            if (cit->second.last_frame_id != cur_frame_id) {
                ctex = cit->second.tex; // Cross-frame in-place reuse!
            } else {
                pending_retired_texs.push_back(RetiredTex{cit->second.tex, kClutPoolKey, kClutBytes});
                ctex = acquire_private_tex(8u, 0u, 1u, kClutBytes);
            }
        } else {
            if (clut_tex_cache.size() >= 64u) {
                for (auto& [k, ent] : clut_tex_cache) {
                    if (ent.tex) pending_retired_texs.push_back(RetiredTex{ent.tex, kClutPoolKey, kClutBytes});
                }
                clut_tex_cache.clear();
            }
            ctex = acquire_private_tex(8u, 0u, 1u, kClutBytes);
        }
        if (!ctex) return white_tex;

        const size_t off = (frame_staging.size() + 15u) & ~size_t(15u);
        if (!frame_staging.resize_uninit(off + kClutBytes)) return white_tex;
        std::memcpy(frame_staging.data() + off, pal, kClutBytes);

        PendingTexUpload up{};
        up.tex = ctex;
        up.mip_level = 0;
        up.width = 256;
        up.height = 1;
        up.staging_offset = off;
        up.bytes_per_row = kClutBytes;
        frame_uploads.push_back(up);

        clut_tex_cache[slot_key] = ClutTexEntry{ctex, pal_h, cur_frame_id};
        return ctex;
    }

    id<MTLTexture> resolve_texture(const Gs& gs, const GsDrawCall& dc, uint32_t dst_fbp,
                                   bool& out_self_feedback, int32_t& out_rtt_fbp,
                                   float& out_rt_uv_sx, float& out_rt_uv_sy,
                                   bool& out_alpha_le_128, uint8_t& out_min_tex_a, uint8_t& out_max_tex_a,
                                   uint8_t& out_first_valid_mip,
                                   uint8_t& out_rtt_clut_mode,
                                   bool& out_use_alpha_idx_r8,
                                   __strong id<MTLTexture>& out_clut_tex) {
        out_self_feedback = false;
        out_rtt_fbp = -1;
        out_rt_uv_sx = 1.0f;
        out_rt_uv_sy = 1.0f;
        out_alpha_le_128 = false;
        out_min_tex_a = 0;
        out_max_tex_a = 255;
        out_first_valid_mip = 0;
        out_rtt_clut_mode = 0;
        out_use_alpha_idx_r8 = false;
        out_clut_tex = nil;
        const uint64_t tex0 = dc.ctx.tex0;
        const uint32_t tbp  = static_cast<uint32_t>(tex0 & 0x3FFFu);
        const uint32_t tbw  = static_cast<uint32_t>((tex0 >> 14) & 0x3Fu);
        const GsPsm    psm  = static_cast<GsPsm>((tex0 >> 20) & 0x3Fu);
        const uint32_t tw   = std::min<uint32_t>(static_cast<uint32_t>((tex0 >> 26) & 0xFu), 10u);
        const uint32_t th   = std::min<uint32_t>(static_cast<uint32_t>((tex0 >> 30) & 0xFu), 10u);
        const uint32_t cbp  = static_cast<uint32_t>((tex0 >> 37) & 0x3FFFu);
        const uint32_t cpsm_raw = static_cast<uint32_t>((tex0 >> 51) & 0xFu);
        const GsPsm    cpsm = (cpsm_raw == 0u) ? GsPsm::PSMCT32 : static_cast<GsPsm>(cpsm_raw);
        const uint32_t csm  = static_cast<uint32_t>((tex0 >> 55) & 1u);
        const uint32_t csa  = static_cast<uint32_t>((tex0 >> 56) & 0x1Fu);

        // Check if this texture is an active GPU Render Target (RTT post-FX / bloom / PSMT8H depth fog)
        const bool is_rt_direct = (psm == GsPsm::PSMCT32 || psm == GsPsm::PSMCT24 ||
                                   psm == GsPsm::PSMCT16 || psm == GsPsm::PSMCT16S);
        const bool is_rt_alpha_idx = (psm == GsPsm::PSMT8H || psm == GsPsm::PSMT4HL || psm == GsPsm::PSMT4HH);
        if ((tbp & 31u) == 0u && (is_rt_direct || is_rt_alpha_idx)) {
            const uint32_t rt_fbp = tbp >> 5;
            RtEntry* rtp = (rt_fbp < GS_NUM_PAGES) ? rt_by_fbp[rt_fbp] : nullptr;
            if (rtp && rtp->color_tex &&
                rtp->last_gpu_write_seq > rtp->last_vram_write_seq) {
                out_rtt_fbp = static_cast<int32_t>(rt_fbp);
                out_rt_uv_sx = (static_cast<float>(1u << tw) * rtp->eff_sx) / static_cast<float>(rtp->scaled_w);
                out_rt_uv_sy = (static_cast<float>(1u << th) * rtp->eff_sy) / static_cast<float>(rtp->scaled_h);
                if (is_rt_alpha_idx) {
                    out_rtt_clut_mode = (psm == GsPsm::PSMT8H) ? 1u : ((psm == GsPsm::PSMT4HL) ? 2u : 3u);
                    out_clut_tex = resolve_clut_texture(gs, dc.clut_snap_id, cbp, psm, cpsm, csa, dc.texa, out_alpha_le_128);
                    if (rtp->alpha_idx_valid) {
                        // Read R8Unorm sidecar directly while writing color_tex -> ZERO 33 MB self-feedback blit!
                        out_use_alpha_idx_r8 = true;
                    }
                }
                if (rt_fbp == dst_fbp && !out_use_alpha_idx_r8) out_self_feedback = true;
                ++frame_stat_tex_hits;
                return rtp->color_tex;
            }
        }

        const uint32_t max_dim_lvl = std::max(tw, th);
        const uint32_t mxl = std::min<uint32_t>(static_cast<uint32_t>((dc.ctx.tex1 >> 2) & 7u), std::min<uint32_t>(6u, max_dim_lvl));
        const uint32_t mmin = static_cast<uint32_t>((dc.ctx.tex1 >> 6) & 7u);
        const uint32_t mip_top = (mxl > 0u && mmin >= 2u) ? mxl : 0u;

        const bool is_4bit = (psm == GsPsm::PSMT4 || psm == GsPsm::PSMT4HL || psm == GsPsm::PSMT4HH);
        const bool indexed = is_4bit || (psm == GsPsm::PSMT8 || psm == GsPsm::PSMT8H);

        // O(1) direct-mapped FastTexBindSlot[1024] hot-bind lookup with memoized CLUT content hash
        // and per-texture page-gen survival:
        //   - Memoizes 8-bit 1 KiB CLUT content hash ONCE per gs.clut_gen() -> alternating PSMT8 materials
        //     hit FastTexBindSlot directly with 0 unordered_map lookups & 0 LRU splices (100% immune to
        //     VRAM-vs-CLUT races when a CLUT slot is overwritten mid-frame!).
        constexpr uint64_t kFastTex0Mask = ~((7ULL << 61) | (7ULL << 34));
        constexpr uint64_t kFastTex1Mask = (7ULL << 2) | (7ULL << 6) | (1ULL << 9);
        const uint64_t fb_tex0    = tex0 & kFastTex0Mask;
        const uint64_t fb_tex1    = dc.ctx.tex1 & kFastTex1Mask;
        const uint64_t fb_mip1    = mip_top ? dc.ctx.miptbp1 : 0ULL;
        const uint64_t fb_mip2    = (mip_top > 3u) ? dc.ctx.miptbp2 : 0ULL;
        const uint64_t fb_texclut = (indexed && csm != 0u) ? dc.texclut : 0ULL;
        const uint64_t cur_vgen   = gs.vram_gen();
        const uint64_t cur_cgen   = indexed ? gs.clut_snap_gen(dc.clut_snap_id) : 0ULL;
        const uint64_t* pgen      = gs.page_generations();
        const uint32_t* clut_ptr  = indexed ? gs.clut_snap_data(dc.clut_snap_id) : nullptr;

        uint64_t clut_h = 0;
        if (indexed) {
            const uint64_t seed = hash_mix(cbp, (static_cast<uint64_t>(cpsm) << 8) | (csm << 6) | csa);
            const bool is_16c = (cpsm == GsPsm::PSMCT16 || cpsm == GsPsm::PSMCT16S);
            const auto* clut_bytes = reinterpret_cast<const uint8_t*>(clut_ptr);
            if (!is_4bit && !is_16c && dc.clut_snap_id < 256u) {
                uint64_t base_h;
                if (snap_hash_gen[dc.clut_snap_id] == cur_cgen) {
                    base_h = snap_hash_val[dc.clut_snap_id];
                } else {
                    base_h = hash_bytes(clut_bytes, 1024u);
                    snap_hash_gen[dc.clut_snap_id] = cur_cgen;
                    snap_hash_val[dc.clut_snap_id] = base_h;
                }
                clut_h = hash_mix(seed, base_h);
            } else {
                if (cur_cgen != cached_clut_gen) {
                    cached_clut_gen         = cur_cgen;
                    cached_clut32_valid     = false;
                    cached_clut16_lo_valid  = false;
                    cached_clut16_hi_valid  = false;
                    cached_clut4_valid_mask = 0ULL;
                }
                if (is_4bit) {
                    if (is_16c) {
                        const uint32_t slot4 = csa & 31u;
                        const uint64_t bit4 = 1ULL << slot4;
                        if ((cached_clut4_valid_mask & bit4) == 0ULL) {
                            const uint32_t off = ((slot4 * 16u) & 511u) * 2u;
                            cached_clut4_hashes[slot4] = hash_bytes(clut_bytes + off, 32u);
                            cached_clut4_valid_mask |= bit4;
                        }
                        clut_h = hash_mix(seed, cached_clut4_hashes[slot4]);
                    } else {
                        const uint32_t slot4 = 32u + (csa & 15u);
                        const uint64_t bit4 = 1ULL << slot4;
                        if ((cached_clut4_valid_mask & bit4) == 0ULL) {
                            const uint32_t off = (((csa & 15u) * 16u) & 255u) * 4u;
                            cached_clut4_hashes[slot4] = hash_bytes(clut_bytes + off, 64u);
                            cached_clut4_valid_mask |= bit4;
                        }
                        clut_h = hash_mix(seed, cached_clut4_hashes[slot4]);
                    }
                } else {
                    if (is_16c) {
                        if (csa & 16u) {
                            if (!cached_clut16_hi_valid) {
                                cached_clut16_hi_hash = hash_bytes(clut_bytes + 512u, 512u);
                                cached_clut16_hi_valid = true;
                            }
                            clut_h = hash_mix(seed, cached_clut16_hi_hash);
                        } else {
                            if (!cached_clut16_lo_valid) {
                                cached_clut16_lo_hash = hash_bytes(clut_bytes, 512u);
                                cached_clut16_lo_valid = true;
                            }
                            clut_h = hash_mix(seed, cached_clut16_lo_hash);
                        }
                    } else {
                        if (!cached_clut32_valid) {
                            cached_clut32_hash = hash_bytes(clut_bytes, 1024u);
                            cached_clut32_valid = true;
                        }
                        clut_h = hash_mix(seed, cached_clut32_hash);
                    }
                }
            }
        }

        const uint32_t fidx    = static_cast<uint32_t>((hash_mix(fb_tex0, fb_tex1 ^ clut_h) ^ (dc.texa >> 32)) & (kFastBindSize - 1u));
        FastTexBindSlot& fslot = fast_bind[fidx];

        uint64_t computed_mask[8] = {};
        bool     mask_computed = false;
        auto compute_tex_gen_h = [&](bool record_mask) noexcept -> uint64_t {
            if (record_mask) {
                std::memset(computed_mask, 0, sizeof(computed_mask));
                mask_computed = true;
            }
            uint64_t gh = 0x5041474553484153ULL;
            for (uint32_t lvl = 0; lvl <= mip_top; ++lvl) {
                uint32_t lbp = 0, lbw = 0;
                mip_base_bw(dc.ctx, lvl, tw, th, lbp, lbw);
                const uint32_t lw = std::max<uint32_t>(1u, 1u << (tw > lvl ? tw - lvl : 0u));
                const uint32_t lh = std::max<uint32_t>(1u, 1u << (th > lvl ? th - lvl : 0u));
                gh = hash_tex_pages(pgen, lbp, lbw, psm, lw, lh, gh, record_mask ? computed_mask : nullptr);
            }
            return gh;
        };

        bool     gen_h_computed = false;
        uint64_t gen_h = 0;
        if (fslot.bind_epoch == fast_bind_epoch &&
            fslot.tex != nil &&
            fslot.clut_hash == clut_h &&
            fslot.tex0 == fb_tex0 &&
            fslot.tex1 == fb_tex1 &&
            fslot.miptbp1 == fb_mip1 &&
            fslot.miptbp2 == fb_mip2 &&
            fslot.texa == dc.texa &&
            fslot.texclut == fb_texclut) {
            if (fslot.vram_gen == cur_vgen) {
                out_alpha_le_128    = fslot.alpha_le_128;
                out_min_tex_a       = fslot.min_tex_a;
                out_max_tex_a       = fslot.max_tex_a;
                out_first_valid_mip = fslot.first_valid_mip;
                ++frame_stat_tex_hits;
                return fslot.tex;
            }
            // fslot.clut_hash == clut_h ALREADY verified active CLUT bytes; check texel page(s) in O(1)!
            if (fslot.single_page_idx < GS_NUM_PAGES) {
                if (pgen[fslot.single_page_idx] == fslot.single_page_gen) {
                    fslot.vram_gen      = cur_vgen;
                    out_alpha_le_128    = fslot.alpha_le_128;
                    out_min_tex_a       = fslot.min_tex_a;
                    out_max_tex_a       = fslot.max_tex_a;
                    out_first_valid_mip = fslot.first_valid_mip;
                    ++frame_stat_tex_hits;
                    return fslot.tex;
                }
            } else {
                // O(1) 512-page bitmask check: if none of this texture's pages changed since frame_base_vgen
                // (or prev_frame_base_vgen), skip multi-page compute_tex_gen_h() completely in 8 bitwise ANDs!
                const uint64_t* dmask = nullptr;
                if (fslot.vram_gen >= frame_base_vgen) {
                    dmask = frame_dirty_pages;
                } else if (fslot.vram_gen >= prev_frame_base_vgen) {
                    dmask = two_frame_dirty_pages;
                }
                if (dmask != nullptr) {
                    const uint64_t hit =
                        (fslot.page_mask[0] & dmask[0]) | (fslot.page_mask[1] & dmask[1]) |
                        (fslot.page_mask[2] & dmask[2]) | (fslot.page_mask[3] & dmask[3]) |
                        (fslot.page_mask[4] & dmask[4]) | (fslot.page_mask[5] & dmask[5]) |
                        (fslot.page_mask[6] & dmask[6]) | (fslot.page_mask[7] & dmask[7]);
                    if (hit == 0ULL) {
                        fslot.vram_gen      = cur_vgen;
                        out_alpha_le_128    = fslot.alpha_le_128;
                        out_min_tex_a       = fslot.min_tex_a;
                        out_max_tex_a       = fslot.max_tex_a;
                        out_first_valid_mip = fslot.first_valid_mip;
                        ++frame_stat_tex_hits;
                        return fslot.tex;
                    }
                }
                gen_h = compute_tex_gen_h(true);
                gen_h_computed = true;
                if (gen_h == fslot.gen_h) {
                    fslot.vram_gen      = cur_vgen;
                    out_alpha_le_128    = fslot.alpha_le_128;
                    out_min_tex_a       = fslot.min_tex_a;
                    out_max_tex_a       = fslot.max_tex_a;
                    out_first_valid_mip = fslot.first_valid_mip;
                    ++frame_stat_tex_hits;
                    return fslot.tex;
                }
            }
        }

        // Two-tier content hashing:
        //   Tier 1 (O(pages)): hash monotonic page_gen_[] across mip 0..mip_top -> memoized in tex_slot_hashes.
        //   Tier 2 (only on gen change): hash exact VRAM texel bytes so ping-pong/re-expanded identical VQ
        //   textures hit the existing MTLTexture with ZERO false misses & ZERO decode/blit!
        if (!gen_h_computed) {
            gen_h = compute_tex_gen_h(true);
        }

        TexSlotKey skey{};
        skey.tbp     = tbp;
        skey.tbw     = static_cast<uint16_t>(tbw);
        skey.psm     = static_cast<uint8_t>(psm);
        skey.tw      = static_cast<uint8_t>(tw);
        skey.th      = static_cast<uint8_t>(th);
        skey.mxl     = static_cast<uint8_t>(mip_top);
        skey.miptbp1 = fb_mip1;
        skey.miptbp2 = fb_mip2;

        if (tex_slot_table.empty()) tex_slot_table.resize(kSlotHashSize);
        const uint32_t smask = kSlotHashSize - 1u;
        uint32_t sidx = static_cast<uint32_t>(TexSlotKeyHash{}(skey)) & smask;
        TexSlotHashEntry* found_slot = nullptr;
        for (uint32_t probe = 0; probe < 16u; ++probe) {
            TexSlotHashEntry& e = tex_slot_table[(sidx + probe) & smask];
            if (e.epoch != tex_slot_epoch) {
                found_slot = &e;
                break;
            }
            if (e.key == skey) {
                found_slot = &e;
                break;
            }
        }

        uint64_t pixel_h = 0;
        if (found_slot && found_slot->epoch == tex_slot_epoch && found_slot->last_gen_hash == gen_h) {
            pixel_h = found_slot->pixel_hash;
        } else {
            const uint8_t* vram = gs.vram();
            pixel_h = 0x5652414D434F4E54ULL;
            for (uint32_t lvl = 0; lvl <= mip_top; ++lvl) {
                uint32_t lbp = 0, lbw = 0;
                mip_base_bw(dc.ctx, lvl, tw, th, lbp, lbw);
                const uint32_t lw = std::max<uint32_t>(1u, 1u << (tw > lvl ? tw - lvl : 0u));
                const uint32_t lh = std::max<uint32_t>(1u, 1u << (th > lvl ? th - lvl : 0u));
                pixel_h = hash_vram_mip_content(vram, lbp, lbw, psm, lw, lh, pixel_h);
            }
            if (found_slot && found_slot->epoch == tex_slot_epoch) {
                found_slot->last_gen_hash = gen_h;
                found_slot->pixel_hash    = pixel_h;
            } else {
                if (tex_slot_count >= (kSlotHashSize / 2u)) {
                    clear_tex_slot_table();
                    found_slot = &tex_slot_table[sidx];
                } else if (!found_slot) {
                    found_slot = &tex_slot_table[sidx];
                }
                if (found_slot->epoch != tex_slot_epoch) ++tex_slot_count;
                found_slot->key           = skey;
                found_slot->last_gen_hash = gen_h;
                found_slot->pixel_hash    = pixel_h;
                found_slot->epoch         = tex_slot_epoch;
            }
        }

        auto populate_fast_bind = [&](id<MTLTexture> resolved_tex, bool alpha_ok,
                                      uint8_t min_a, uint8_t max_a, uint8_t valid_mip) noexcept {
            uint16_t sp_idx = 0xFFFFu;
            uint64_t sp_gen = 0;
            if (mip_top == 0u) {
                uint32_t pw = 64u, ph = 32u, bpp = 32u;
                switch (psm) {
                    case GsPsm::PSMCT16: case GsPsm::PSMCT16S:
                    case GsPsm::PSMZ16:  case GsPsm::PSMZ16S: pw = 64u; ph = 64u; bpp = 16u; break;
                    case GsPsm::PSMT8:   pw = 128u; ph = 64u; bpp = 8u; break;
                    case GsPsm::PSMT4:   pw = 128u; ph = 128u; bpp = 4u; break;
                    default:             pw = 64u; ph = 32u; bpp = 32u; break;
                }
                const uint32_t bw_px = 1u << tw;
                const uint32_t bh_px = 1u << th;
                if (bw_px <= pw && bh_px <= ph) {
                    const uint32_t base_byte = tbp * 256u;
                    const uint32_t tex_bytes = std::max<uint32_t>(1u, (bw_px * bh_px * bpp + 7u) / 8u);
                    const uint32_t page_span = ((tbp & 31u) != 0u) ? GS_PAGE_SIZE : std::min<uint32_t>(GS_PAGE_SIZE, tex_bytes);
                    const uint32_t p0 = (base_byte & GS_VRAM_MASK) >> 13;
                    const uint32_t p1 = ((base_byte + page_span - 1u) & GS_VRAM_MASK) >> 13;
                    if (p0 == p1) {
                        sp_idx = static_cast<uint16_t>(p0);
                        sp_gen = pgen[p0];
                    }
                }
            }
            fslot.tex0            = fb_tex0;
            fslot.tex1            = fb_tex1;
            fslot.miptbp1         = fb_mip1;
            fslot.miptbp2         = fb_mip2;
            fslot.texa            = dc.texa;
            fslot.texclut         = fb_texclut;
            fslot.vram_gen        = cur_vgen;
            fslot.clut_hash       = clut_h;
            fslot.gen_h           = gen_h;
            fslot.single_page_idx = sp_idx;
            fslot.single_page_gen = sp_gen;
            if (mask_computed) {
                std::memcpy(fslot.page_mask, computed_mask, sizeof(fslot.page_mask));
            } else {
                std::memset(fslot.page_mask, 0xFF, sizeof(fslot.page_mask));
            }
            fslot.bind_epoch      = fast_bind_epoch;
            fslot.tex             = resolved_tex;
            fslot.first_valid_mip = valid_mip;
            fslot.min_tex_a       = min_a;
            fslot.max_tex_a       = max_a;
            fslot.alpha_le_128    = alpha_ok;
        };

        TexCacheKey key{};
        key.content_hash = hash_mix(pixel_h, clut_h);
        key.psm          = static_cast<uint8_t>(psm);
        key.tw           = static_cast<uint8_t>(tw);
        key.th           = static_cast<uint8_t>(th);
        key.mxl          = static_cast<uint8_t>(mip_top);
        key.texa         = dc.texa;

        auto it = tex_cache.find(key);
        if (it != tex_cache.end()) {
            if (it->second.last_frame_id != cur_frame_id) {
                if (it->second.lru_it != tex_lru.begin()) {
                    tex_lru.splice(tex_lru.begin(), tex_lru, it->second.lru_it);
                }
                it->second.last_frame_id = cur_frame_id;
            }
            out_alpha_le_128    = it->second.alpha_le_128;
            out_min_tex_a       = it->second.min_tex_a;
            out_max_tex_a       = it->second.max_tex_a;
            out_first_valid_mip = it->second.first_valid_mip;
            populate_fast_bind(it->second.tex, it->second.alpha_le_128,
                               it->second.min_tex_a, it->second.max_tex_a, it->second.first_valid_mip);
            ++frame_stat_tex_hits;
            return it->second.tex;
        }

        const uint32_t base_w = 1u << tw;
        const uint32_t base_h = 1u << th;
        const uint32_t mip_count = mip_top + 1u;
        const uint32_t pkey = (tw << 16) | (th << 8) | mip_count;
        size_t expected_bytes = 0;
        for (uint32_t lvl = 0; lvl < mip_count; ++lvl) {
            const uint32_t lw = std::max<uint32_t>(1u, base_w >> lvl);
            const uint32_t lh = std::max<uint32_t>(1u, base_h >> lvl);
            expected_bytes += static_cast<size_t>(lw) * lh * 4u;
        }

        evict_tex_cache_if_needed();
        id<MTLTexture> tex = acquire_private_tex(tw, th, mip_count, expected_bytes);
        if (!tex) return white_tex;

        size_t total_bytes = 0;
        uint32_t min_tex_alpha = 255u;
        uint32_t max_tex_alpha = 0u;
        uint8_t first_nonzero_rgba = 0xFFu;
        uint8_t first_nonzero_rgb  = 0xFFu;
        for (uint32_t lvl = 0; lvl < mip_count; ++lvl) {
            uint32_t lbp = 0, lbw = 0;
            mip_base_bw(dc.ctx, lvl, tw, th, lbp, lbw);
            const uint32_t lw = std::max<uint32_t>(1u, base_w >> lvl);
            const uint32_t lh = std::max<uint32_t>(1u, base_h >> lvl);
            const size_t row_bytes = static_cast<size_t>(lw) * 4u;
            const size_t lvl_bytes = row_bytes * lh;
            const size_t npx = static_cast<size_t>(lw) * lh;
            if (!decode_scratch.resize_uninit(npx)) {
                pending_retired_texs.push_back(RetiredTex{tex, pkey, expected_bytes});
                return white_tex;
            }
            gs.decode_texture_rgba8_clut(lbp, lbw, psm, lw, lh, cbp, cpsm, csm, csa, dc.texa,
                                         decode_scratch.data(), clut_ptr);
            uint32_t or_a = 0;
            const uint32_t* spx = decode_scratch.data();
            size_t pi = 0;
#if defined(__aarch64__)
            uint32x4_t or_v  = vdupq_n_u32(0u);
            uint32x4_t min_v = vdupq_n_u32(255u);
            uint32x4_t max_v = vdupq_n_u32(0u);
            for (; pi + 4u <= npx; pi += 4u) {
                const uint32x4_t px = vld1q_u32(spx + pi);
                or_v = vorrq_u32(or_v, px);
                const uint32x4_t av = vshrq_n_u32(px, 24);
                min_v = vminq_u32(min_v, av);
                max_v = vmaxq_u32(max_v, av);
            }
            or_a = vgetq_lane_u32(or_v, 0) | vgetq_lane_u32(or_v, 1) |
                   vgetq_lane_u32(or_v, 2) | vgetq_lane_u32(or_v, 3);
            min_tex_alpha = std::min(min_tex_alpha, vminvq_u32(min_v));
            max_tex_alpha = std::max(max_tex_alpha, vmaxvq_u32(max_v));
#endif
            for (; pi < npx; ++pi) {
                const uint32_t px = spx[pi];
                or_a |= px;
                const uint32_t a = px >> 24;
                if (a < min_tex_alpha) min_tex_alpha = a;
                if (a > max_tex_alpha) max_tex_alpha = a;
            }
            if (first_nonzero_rgba == 0xFFu && or_a != 0u) {
                first_nonzero_rgba = static_cast<uint8_t>(lvl);
            }
            if (first_nonzero_rgb == 0xFFu && (or_a & 0x00FFFFFFu) != 0u) {
                first_nonzero_rgb = static_cast<uint8_t>(lvl);
            }

            // Align staging offset to 16 bytes for Metal blit encoder
            const size_t off = (frame_staging.size() + 15u) & ~size_t(15u);
            if (!frame_staging.resize_uninit(off + lvl_bytes)) {
                pending_retired_texs.push_back(RetiredTex{tex, pkey, expected_bytes});
                return white_tex;
            }
            std::memcpy(frame_staging.data() + off, decode_scratch.data(), lvl_bytes);

            PendingTexUpload up{};
            up.tex = tex;
            up.mip_level = lvl;
            up.width = lw;
            up.height = lh;
            up.staging_offset = off;
            up.bytes_per_row = row_bytes;
            frame_uploads.push_back(up);
            total_bytes += lvl_bytes;
        }

        const bool alpha_ok = (max_tex_alpha <= 0x80u);
        const uint8_t min_a8 = static_cast<uint8_t>(std::min<uint32_t>(min_tex_alpha, 255u));
        const uint8_t max_a8 = static_cast<uint8_t>(std::min<uint32_t>(max_tex_alpha, 255u));
        const uint8_t valid_mip = (first_nonzero_rgb != 0xFFu)
            ? first_nonzero_rgb
            : ((first_nonzero_rgba != 0xFFu) ? first_nonzero_rgba : 0u);
        tex_lru.push_front(key);
        TexCacheEntry ent{};
        ent.tex             = tex;
        ent.last_frame_id   = cur_frame_id;
        ent.bytes           = total_bytes;
        ent.pool_key        = pkey;
        ent.alpha_le_128    = alpha_ok;
        ent.min_tex_a       = min_a8;
        ent.max_tex_a       = max_a8;
        ent.first_valid_mip = valid_mip;
        ent.lru_it          = tex_lru.begin();
        tex_cache.emplace(key, ent);
        tex_cache_bytes += total_bytes;
        out_alpha_le_128    = alpha_ok;
        out_min_tex_a       = min_a8;
        out_max_tex_a       = max_a8;
        out_first_valid_mip = valid_mip;
        populate_fast_bind(tex, alpha_ok, min_a8, max_a8, valid_mip);

        ++frame_stat_tex_misses;
        ++frame_stat_tex_uploads;
        return tex;
    }

    void ensure_slot_vram_disp_tex(RingSlot& slot, uint32_t w, uint32_t h) {
        if (slot.vram_disp_tex && slot.vram_disp_w == w && slot.vram_disp_h == h) return;
        MTLTextureDescriptor* td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                      width:w
                                                                                     height:h
                                                                                  mipmapped:NO];
        td.storageMode = MTLStorageModeShared;
        td.usage = MTLTextureUsageShaderRead;
        slot.vram_disp_tex = [device newTextureWithDescriptor:td];
        slot.vram_disp_w = w;
        slot.vram_disp_h = h;
    }

    void ensure_feedback_tex(uint32_t w, uint32_t h) {
        if (feedback_tex && feedback_w == w && feedback_h == h) return;
        MTLTextureDescriptor* td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                      width:w
                                                                                     height:h
                                                                                  mipmapped:NO];
        td.storageMode = MTLStorageModePrivate;
        td.usage = MTLTextureUsageShaderRead;
        feedback_tex = [device newTextureWithDescriptor:td];
        feedback_w = w;
        feedback_h = h;
    }

    void compute_aspect_viewport(uint32_t dst_w, uint32_t dst_h, double& vx, double& vy, double& vw, double& vh) const noexcept {
        if (cfg.fill_screen) {
            vx = 0.0; vy = 0.0; vw = dst_w; vh = dst_h;
            return;
        }
        const double target_ar = (cfg.aspect_ratio > 0.1f) ? static_cast<double>(cfg.aspect_ratio) : (16.0 / 9.0);
        const double dst_ar = static_cast<double>(dst_w) / static_cast<double>(std::max(dst_h, 1u));
        if (std::abs(dst_ar - target_ar) < 0.01) {
            vx = 0.0; vy = 0.0; vw = dst_w; vh = dst_h;
        } else if (dst_ar > target_ar) {
            vh = dst_h;
            vw = std::round(dst_h * target_ar);
            vx = std::floor((dst_w - vw) * 0.5);
            vy = 0.0;
        } else {
            vw = dst_w;
            vh = std::round(dst_w / target_ar);
            vx = 0.0;
            vy = std::floor((dst_h - vh) * 0.5);
        }
    }
};

// ============================================================================
// MetalRenderer Public API
// ============================================================================

MetalRenderer::MetalRenderer() : impl_(std::make_unique<Impl>()) {}

MetalRenderer::~MetalRenderer() {
    shutdown();
}

bool MetalRenderer::init(const RendererConfig& cfg, void* ca_metal_layer) {
    if (!impl_) return false;
    if (impl_->initialized) shutdown();
    @autoreleasepool {
        impl_->cfg = cfg;
        if (impl_->metalfx_override_set) {
            impl_->cfg.enable_metalfx = impl_->metalfx_override_val;
        }
        impl_->metalfx_enabled.store(impl_->cfg.enable_metalfx, std::memory_order_release);
        impl_->cfg.scale = std::clamp(cfg.scale, 1, 6);
        impl_->cfg.anisotropy = std::clamp(cfg.anisotropy, 1, 16);
        impl_->last_drawable_w = cfg.output_width;
        impl_->last_drawable_h = cfg.output_height;
        impl_->paused.store(false, std::memory_order_release);
        impl_->device = MTLCreateSystemDefaultDevice();
        if (!impl_->device) {
            log_msg(LogLevel::Error, "metal", "No Metal GPU device available");
            return false;
        }
        impl_->queue = [impl_->device newCommandQueue];
        if (!impl_->queue) return false;

        impl_->in_flight_sem = dispatch_semaphore_create(kMaxInFlight);

        if (ca_metal_layer && !cfg.headless) {
            CAMetalLayer* l = (__bridge CAMetalLayer*)ca_metal_layer;
            l.device = impl_->device;
            l.pixelFormat = MTLPixelFormatBGRA8Unorm;
            l.framebufferOnly = YES;
            l.maximumDrawableCount = cfg.vsync ? 2 : kMaxInFlight;
            l.allowsNextDrawableTimeout = YES;
            l.opaque = YES;
            l.displaySyncEnabled = cfg.vsync ? YES : NO;
            l.drawableSize = CGSizeMake(std::max(cfg.output_width, 1u), std::max(cfg.output_height, 1u));
            impl_->layer = l;
        } else {
            impl_->layer = nil;
            impl_->ensure_offscreen(cfg.output_width ? cfg.output_width : 1920u,
                                    cfg.output_height ? cfg.output_height : 1080u);
        }

        if (!impl_->build_pipelines()) {
            impl_->in_flight_sem = nil;
            impl_->layer = nil;
            impl_->queue = nil;
            impl_->device = nil;
            return false;
        }

        impl_->frame_uniforms.reserve(512);
        impl_->frame_draws.reserve(512);
        impl_->initialized = true;
        impl_->fps_t0 = std::chrono::steady_clock::now();

        log_msg(LogLevel::Info, "metal",
                "MetalGS ready on %s | scale=%dx aniso=%dx metalfx=%d target=%dHz headless=%d (%ux%u)",
                impl_->device.name ? impl_->device.name.UTF8String : "Apple GPU",
                impl_->cfg.scale, impl_->cfg.anisotropy, impl_->cfg.enable_metalfx ? 1 : 0,
                impl_->cfg.target_hz,
                impl_->layer ? 0 : 1, impl_->cfg.output_width, impl_->cfg.output_height);
        return true;
    }
}

void MetalRenderer::shutdown() {
    if (!impl_ || !impl_->initialized) return;
    @autoreleasepool {
        if (impl_->last_pcb) {
            [impl_->last_pcb waitUntilCompleted];
            impl_->last_pcb = nil;
        }
        // Release any lazily-acquired active RingSlot permit BEFORE draining all kMaxInFlight permits!
        if (impl_->slot_acquired && impl_->in_flight_sem) {
            impl_->slot_acquired = false;
            impl_->active_vert_count = 0;
            impl_->active_vert_cap = 0;
            impl_->active_vptr = nullptr;
            dispatch_semaphore_signal(impl_->in_flight_sem);
        }
        // Drain ALL kMaxInFlight permits so every async completedHandler (which touches stats_mtx
        // before signaling sem) has completely exited, then restore initial count before release!
        if (impl_->in_flight_sem) {
            for (int i = 0; i < kMaxInFlight; ++i) {
                dispatch_semaphore_wait(impl_->in_flight_sem, DISPATCH_TIME_FOREVER);
            }
            for (int i = 0; i < kMaxInFlight; ++i) {
                dispatch_semaphore_signal(impl_->in_flight_sem);
            }
            impl_->in_flight_sem = nil;
        }
        impl_->rt_pool.clear();
        std::memset(impl_->rt_by_fbp, 0, sizeof(impl_->rt_by_fbp));
        impl_->rt_min_page = 512u;
        impl_->rt_max_page_end = 0u;
        impl_->depth_pool.clear();
        std::memset(impl_->known_zbp_valid, 0, sizeof(impl_->known_zbp_valid));
        impl_->known_zbp_count = 0;
        impl_->pending_zbp_clear.clear();
        impl_->clear_tex_slot_table();
        impl_->tex_slot_table.clear();
        impl_->tex_cache.clear();
        impl_->tex_lru.clear();
        impl_->tex_pool.clear();
        impl_->pending_retired_texs.clear();
        impl_->tex_pool_bytes = 0;
        impl_->tex_cache_bytes = 0;
        impl_->clut_tex_cache.clear();
        impl_->invalidate_fast_bind(true);
        impl_->cached_clut_gen = 0;
        impl_->cached_clut32_valid = false;
        impl_->cached_clut16_lo_valid = false;
        impl_->cached_clut16_hi_valid = false;
        impl_->cached_clut4_valid_mask = 0ULL;
        std::memset(impl_->snap_hash_gen, 0, sizeof(impl_->snap_hash_gen));
        impl_->prev_pgen_init = false;
        impl_->prev_pgen_vgen = 0;
        std::memset(impl_->frame_dirty_pages, 0, sizeof(impl_->frame_dirty_pages));
        std::memset(impl_->prev_frame_dirty_pages, 0, sizeof(impl_->prev_frame_dirty_pages));
        std::memset(impl_->two_frame_dirty_pages, 0, sizeof(impl_->two_frame_dirty_pages));
        impl_->frame_base_vgen = 0;
        impl_->prev_frame_base_vgen = 0;
        std::memset(impl_->known_disp_fbp, 0, sizeof(impl_->known_disp_fbp));
        impl_->last_gpu_end_time = 0.0;
        impl_->frame_draws.clear();
        impl_->active_vert_count = 0;
        impl_->active_vert_cap = 0;
        impl_->active_vptr = nullptr;
        impl_->slot_acquired = false;
        impl_->frame_uniforms.clear();
        impl_->frame_uploads.clear();
        impl_->frame_staging.clear();
        impl_->offscreen_tex = nil;
        impl_->tile_z_tex = nil;
        impl_->tile_z_w = impl_->tile_z_h = 0;
        impl_->depth_memless_tex = nil;
        impl_->depth_memless_w = impl_->depth_memless_h = 0;
        impl_->metalfx_scaler = nil;
        impl_->metalfx_out_tex = nil;
        impl_->metalfx_in_w = impl_->metalfx_in_h = impl_->metalfx_out_w = impl_->metalfx_out_h = 0;
        impl_->last_presented_src = nil;
        impl_->ring_idx = 0;
        for (int i = 0; i < kMaxInFlight; ++i) {
            impl_->ring[i].vram_disp_tex = nil;
            impl_->ring[i].vbuf = nil;
            impl_->ring[i].ubuf = nil;
            impl_->ring[i].staging = nil;
            impl_->ring[i].vcap = 0;
            impl_->ring[i].ucap = 0;
            impl_->ring[i].scap = 0;
            impl_->ring[i].vram_disp_w = 0;
            impl_->ring[i].vram_disp_h = 0;
            impl_->ring[i].retired_texs.clear();
        }
        impl_->feedback_tex = nil;
        impl_->white_tex = nil;
        impl_->fn_vs_gs = nil;
        for (int k = 0; k < kScenePsoCount; ++k) {
            impl_->fn_fs_scene[k] = nil;
            for (int w = 0; w < kWriteMaskCount; ++w) {
                impl_->pso_scene[k][w][0] = nil;
                impl_->pso_scene[k][w][1] = nil;
            }
        }
        for (int k = 0; k < kSceneMrtPsoCount; ++k) {
            impl_->fn_fs_scene_mrt[k] = nil;
            for (int w = 0; w < kWriteMaskCount; ++w) {
                impl_->pso_scene_mrt[k][w][0] = nil;
                impl_->pso_scene_mrt[k][w][1] = nil;
            }
        }
        impl_->pso_depth_to_alpha = nil;
        impl_->pso_depth_to_r8 = nil;
        impl_->pso_present_bgra = nil;
        impl_->pso_present_rgba = nil;
        impl_->pso_overlay_bgra = nil;
        impl_->pso_overlay_rgba = nil;
        {
            std::lock_guard<std::mutex> lk(impl_->overlay_mtx);
            impl_->overlay_tex = nil;
        }
        impl_->layer = nil;
        impl_->archive = nil;
        impl_->library = nil;
        impl_->queue = nil;
        impl_->device = nil;
        impl_->paused.store(false, std::memory_order_release);
        impl_->initialized = false;
    }
}

void MetalRenderer::resize(uint32_t width, uint32_t height) {
    if (!impl_) return;
    width = std::max(width, 1u);
    height = std::max(height, 1u);
    impl_->cfg.output_width = width;
    impl_->cfg.output_height = height;
    impl_->last_drawable_w = width;
    impl_->last_drawable_h = height;
    if (!impl_->initialized) return;
    @autoreleasepool {
        // Never mutate CAMetalLayer.drawableSize off-main-thread; platform_macos.mm owns layer sizing.
        if (!impl_->layer) {
            impl_->ensure_offscreen(width, height);
        }
    }
}

void MetalRenderer::set_metalfx(bool enabled) {
    if (!impl_) return;
    impl_->metalfx_override_set = true;
    impl_->metalfx_override_val = enabled;
    impl_->cfg.enable_metalfx = enabled;
    impl_->metalfx_enabled.store(enabled, std::memory_order_release);
}

void MetalRenderer::set_config(const RendererConfig& cfg) {
    if (!impl_) return;
    const int old_scale = impl_->cfg.scale;
    const int new_scale = std::clamp(cfg.scale, 1, 6);
    const bool scale_changed = (new_scale != old_scale);
    const bool aniso_changed = (std::clamp(cfg.anisotropy, 1, 16) != impl_->cfg.anisotropy);
    impl_->cfg = cfg;
    impl_->cfg.scale = new_scale;
    impl_->cfg.anisotropy = std::clamp(cfg.anisotropy, 1, 16);
    impl_->metalfx_override_val = cfg.enable_metalfx;
    impl_->metalfx_enabled.store(cfg.enable_metalfx, std::memory_order_release);
    if (!impl_->initialized) return;
    @autoreleasepool {
        if (impl_->layer) {
            impl_->layer.displaySyncEnabled = impl_->cfg.vsync ? YES : NO;
        } else if (cfg.output_width && cfg.output_height) {
            impl_->ensure_offscreen(cfg.output_width, cfg.output_height);
        }
        if (scale_changed) {
            if (impl_->last_pcb) [impl_->last_pcb waitUntilCompleted];
            impl_->rt_pool.clear();
            std::memset(impl_->rt_by_fbp, 0, sizeof(impl_->rt_by_fbp));
            impl_->rt_min_page = 512u;
            impl_->rt_max_page_end = 0u;
            impl_->depth_pool.clear();
            impl_->pending_zbp_clear.clear();
            impl_->invalidate_fast_bind(false);
        }
        if (aniso_changed) {
            impl_->build_samplers();
        }
    }
}

const RendererConfig& MetalRenderer::config() const {
    return impl_->cfg;
}

void MetalRenderer::set_paused(bool paused) {
    if (impl_) impl_->paused.store(paused, std::memory_order_release);
}

void MetalRenderer::invalidate_all_caches() {
    if (!impl_ || !impl_->initialized) return;
    @autoreleasepool {
        if (impl_->last_pcb) {
            [impl_->last_pcb waitUntilCompleted];
            impl_->last_pcb = nil;
        }
        if (impl_->slot_acquired && impl_->in_flight_sem) {
            impl_->slot_acquired = false;
            impl_->active_vert_count = 0;
            impl_->active_vert_cap = 0;
            impl_->active_vptr = nullptr;
            dispatch_semaphore_signal(impl_->in_flight_sem);
        }
        impl_->frame_draws.clear();
        impl_->active_vert_count = 0;
        impl_->active_vptr = nullptr;
        impl_->frame_uniforms.clear();
        impl_->frame_uploads.clear();
        impl_->frame_staging.clear();

        impl_->rt_pool.clear();
        std::memset(impl_->rt_by_fbp, 0, sizeof(impl_->rt_by_fbp));
        impl_->rt_min_page = 512u;
        impl_->rt_max_page_end = 0u;
        impl_->depth_pool.clear();
        std::memset(impl_->known_zbp_valid, 0, sizeof(impl_->known_zbp_valid));
        impl_->known_zbp_count = 0;
        std::memset(impl_->known_disp_fbp, 0, sizeof(impl_->known_disp_fbp));
        impl_->pending_zbp_clear.clear();

        impl_->clear_tex_slot_table();
        impl_->tex_cache.clear();
        impl_->tex_lru.clear();
        impl_->tex_pool.clear();
        impl_->pending_retired_texs.clear();
        for (int i = 0; i < kMaxInFlight; ++i) {
            impl_->ring[i].retired_texs.clear();
        }
        impl_->tex_pool_bytes = 0;
        impl_->tex_cache_bytes = 0;
        impl_->clut_tex_cache.clear();
        impl_->invalidate_fast_bind(true);
        impl_->cached_clut_gen = 0;
        impl_->cached_clut32_valid = false;
        impl_->cached_clut16_lo_valid = false;
        impl_->cached_clut16_hi_valid = false;
        impl_->cached_clut4_valid_mask = 0ULL;
        std::memset(impl_->snap_hash_gen, 0, sizeof(impl_->snap_hash_gen));
        impl_->metalfx_scaler = nil;
        impl_->metalfx_out_tex = nil;
        impl_->metalfx_in_w = impl_->metalfx_in_h = impl_->metalfx_out_w = impl_->metalfx_out_h = 0;
        impl_->tile_z_tex = nil;
        impl_->tile_z_w = impl_->tile_z_h = 0;
        impl_->depth_memless_tex = nil;
        impl_->depth_memless_w = impl_->depth_memless_h = 0;

        impl_->prev_pgen_init = false;
        impl_->prev_pgen_vgen = 0;
        std::memset(impl_->frame_dirty_pages, 0, sizeof(impl_->frame_dirty_pages));
        std::memset(impl_->prev_frame_dirty_pages, 0, sizeof(impl_->prev_frame_dirty_pages));
        std::memset(impl_->two_frame_dirty_pages, 0, sizeof(impl_->two_frame_dirty_pages));
        impl_->frame_base_vgen = 0;
        impl_->prev_frame_base_vgen = 0;
        impl_->last_presented_src = nil;
    }
}

void MetalRenderer::set_overlay_rgba(const uint32_t* pixels, uint32_t width, uint32_t height) {
    if (!impl_ || !impl_->initialized) return;
    @autoreleasepool {
        if (!pixels || width == 0 || height == 0) {
            std::lock_guard<std::mutex> lk(impl_->overlay_mtx);
            impl_->overlay_tex = nil;
            return;
        }
        // Allocate a fresh immutable MTLTexture each update; retained command buffers keep
        // any in-flight previous overlay alive until GPU completion (ZERO Invalid Resource!).
        MTLTextureDescriptor* td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                      width:width
                                                                                     height:height
                                                                                  mipmapped:NO];
        td.storageMode = MTLStorageModeShared;
        td.usage = MTLTextureUsageShaderRead;
        id<MTLTexture> tex = [impl_->device newTextureWithDescriptor:td];
        if (tex) {
            [tex replaceRegion:MTLRegionMake2D(0, 0, width, height)
                   mipmapLevel:0
                     withBytes:pixels
                   bytesPerRow:static_cast<NSUInteger>(width) * 4u];
        }
        std::lock_guard<std::mutex> lk(impl_->overlay_mtx);
        impl_->overlay_tex = tex;
    }
}

void MetalRenderer::on_vram_write(uint32_t byte_offset, uint32_t byte_len, uint64_t /*texflush_epoch*/) {
    if (!impl_ || !impl_->initialized || impl_->rt_max_page_end == 0u) return;
    const uint32_t start_off = byte_offset & GS_VRAM_MASK;
    const uint32_t clamped_len = std::min<uint32_t>(std::max(byte_len, 1u), GS_VRAM_SIZE - start_off);
    const uint32_t first_page = start_off >> 13;
    const uint32_t last_page  = (start_off + clamped_len - 1u) >> 13;
    // Fast-path reject: 99.9% of texture uploads & 10,240/frame VQ writes sit above framebuffer pages!
    if (first_page >= impl_->rt_max_page_end || last_page < impl_->rt_min_page) return;
    const uint64_t seq = ++impl_->write_seq;
    bool hit_rt = false;
    for (auto& [fbp, rt] : impl_->rt_pool) {
        const uint32_t page_h  = (rt.fpsm == GsPsm::PSMCT16 || rt.fpsm == GsPsm::PSMCT16S) ? 64u : 32u;
        const uint32_t pages_x = std::max<uint32_t>(1u, rt.fbw ? rt.fbw : ((rt.native_w + 63u) / 64u));
        const uint32_t pages_y = std::max<uint32_t>(1u, (rt.native_h + page_h - 1u) / page_h);
        const uint32_t rt_pages = pages_x * pages_y;
        if (first_page < fbp + rt_pages && last_page >= fbp) {
            rt.last_vram_write_seq = seq;
            rt.alpha_idx_valid = false;
            hit_rt = true;
        }
    }
    if (hit_rt) {
        impl_->invalidate_fast_bind(false);
    }
}

void MetalRenderer::on_texflush(uint64_t /*new_epoch*/) {
    // Texture cache keys already incorporate per-page dirty generations; nothing to purge eagerly.
}

void MetalRenderer::on_local_to_local(uint32_t /*sbp*/, uint32_t /*sbw*/, GsPsm /*spsm*/, uint32_t /*sx*/, uint32_t /*sy*/,
                                      uint32_t dbp, uint32_t dbw, GsPsm /*dpsm*/, uint32_t /*dx*/, uint32_t dy,
                                      uint32_t /*w*/, uint32_t h) {
    const uint32_t byte_off = dbp * 256u + (dy >> 5) * std::max<uint32_t>(1u, dbw) * GS_PAGE_SIZE;
    const uint32_t byte_len = std::max<uint32_t>(1u, ((h + 31u) / 32u) * std::max<uint32_t>(1u, dbw) * GS_PAGE_SIZE);
    on_vram_write(byte_off, byte_len, 0);
}

void MetalRenderer::submit_draws(const Gs& gs, const GsDrawCall* calls, size_t call_count,
                                 const GsVertex* verts, size_t vert_count) {
    if (!impl_ || !impl_->initialized || !calls || call_count == 0 || !verts || vert_count == 0) return;
    if (impl_->paused.load(std::memory_order_acquire)) return;

    @autoreleasepool {
        if (!impl_->acquire_active_slot()) return;
        impl_->sync_dirty_page_mask(gs);
        const GsDisplayInfo cur_disp = gs.current_display_info();
        impl_->frame_uniforms.reserve(impl_->frame_uniforms.size() + call_count);
        impl_->frame_draws.reserve(impl_->frame_draws.size() + call_count);

        // Within-batch VRAM texture cache (keyed by tex0/tex1/mip/texa + clut_snap_id so ClutSnap switches stay exact!)
        constexpr uint64_t kTex0TexMask = ~((7ULL << 61) | (7ULL << 34)); // mask CLD, TFX, TCC
        constexpr uint64_t kTex1TexMask = (7ULL << 2) | (7ULL << 6) | (1ULL << 9); // MXL, MMIN, MTBA
        bool           batch_tex_valid = false;
        uint64_t       batch_tex0 = 0, batch_tex1 = 0, batch_mip1 = 0, batch_mip2 = 0, batch_texa = 0;
        uint16_t       batch_clut_snap_id = 0xFFFFu;
        id<MTLTexture> batch_tex = nil;
        bool           batch_tex_alpha_le_128 = true;
        uint8_t        batch_tex_min_a = 0;
        uint8_t        batch_tex_max_a = 255;
        uint8_t        batch_tex_first_valid_mip = 0;

        for (size_t ci = 0; ci < call_count; ++ci) {
            const GsDrawCall& dc = calls[ci];
            if (dc.vertex_count == 0 || dc.first_vertex + dc.vertex_count > vert_count) continue;

            const GsPrimType ptype = static_cast<GsPrimType>(dc.prim & 7u);
            const bool iip  = (dc.prim & 0x008u) != 0;
            const bool tme  = (dc.prim & 0x010u) != 0;
            const bool fge  = (dc.prim & 0x020u) != 0;
            bool       abe  = (dc.prim & 0x040u) != 0;
            const bool fst  = (dc.prim & 0x100u) != 0;

            const uint32_t fbp   = static_cast<uint32_t>(dc.ctx.frame & 0x1FFu);
            const uint32_t fbw   = static_cast<uint32_t>((dc.ctx.frame >> 16) & 0x3Fu);
            const GsPsm    fpsm  = static_cast<GsPsm>((dc.ctx.frame >> 24) & 0x3Fu);
            uint32_t       fbmsk = static_cast<uint32_t>(dc.ctx.frame >> 32);

            const uint32_t zbp  = static_cast<uint32_t>(dc.ctx.zbuf & 0x1FFu);
            const GsPsm    zpsm = static_cast<GsPsm>(0x30u | static_cast<uint32_t>((dc.ctx.zbuf >> 24) & 0xFu));
            bool           zmsk = ((dc.ctx.zbuf >> 32) & 1u) != 0;

            bool           ate   = (dc.ctx.test & 1u) != 0;
            uint32_t       atst  = static_cast<uint32_t>((dc.ctx.test >> 1) & 7u);
            const uint32_t aref  = static_cast<uint32_t>((dc.ctx.test >> 4) & 0xFFu);
            const uint32_t afail = static_cast<uint32_t>((dc.ctx.test >> 12) & 3u);
            const bool     date  = ((dc.ctx.test >> 14) & 1u) != 0;
            const bool     datm  = ((dc.ctx.test >> 15) & 1u) != 0;
            const bool     zte   = ((dc.ctx.test >> 16) & 1u) != 0;
            const uint32_t ztst  = zte ? static_cast<uint32_t>((dc.ctx.test >> 17) & 3u) : 1u;

            const uint32_t scx0 = static_cast<uint32_t>(dc.ctx.scissor & 0x7FFu);
            const uint32_t scx1 = static_cast<uint32_t>((dc.ctx.scissor >> 16) & 0x7FFu);
            const uint32_t scy0 = static_cast<uint32_t>((dc.ctx.scissor >> 32) & 0x7FFu);
            const uint32_t scy1 = static_cast<uint32_t>((dc.ctx.scissor >> 48) & 0x7FFu);
            if (scx1 < scx0 || scy1 < scy0) continue;

            // Exact PS2 TEST (ATE) algebraic folding (promotes COD3's 399 multi-pass world draws
            // with ATE=1(NEVER, FB_ONLY) from Late-Z discard to Early-Z!):
            if (ate) {
                if (atst == 2u && aref == 0u) atst = 0u;        // av < 0 -> NEVER
                else if (atst == 6u && aref == 0xFFu) atst = 0u; // av > 255 -> NEVER

                if (atst == 1u || (atst == 5u && aref == 0u) || (atst == 3u && aref == 0xFFu)) {
                    ate = false; // ALWAYS / >=0 / <=255
                } else if (atst == 0u) {
                    if (afail == 0u) continue; // KEEP: writes neither FB nor Z
                    ate = false;
                    if (afail == 1u) {
                        zmsk = true; // FB_ONLY: color written, Z write disabled
                    } else if (afail == 2u) {
                        fbmsk = 0xFFFFFFFFu; // ZB_ONLY: Z written, color disabled
                    } else if (afail == 3u) {
                        fbmsk |= 0xFF000000u; // RGB_ONLY: RGB written, Alpha & Z disabled
                        zmsk = true;
                    }
                }
            }

            // Track active Z-buffer base pages (excluding disabled zmsk=1/ztst=ALWAYS dummy zbp=0)
            if (zbp != fbp && (!zmsk || (zte && (ztst == 2u || ztst == 3u)))) {
                impl_->mark_known_zbp(zbp, zpsm);
            }

            // Detect PS2 Color-Write-to-Z-Buffer Alias Clear (e.g. COD3 setting FRAME fbp=0xE0==zbp
            // and drawing untextured vertical strips with RGBAQ = far-Z 0x000001).
            const bool fbp_is_known_z = (fbp < GS_NUM_PAGES) && impl_->known_zbp_valid[fbp];
            const bool is_z_alias_target = fbp_is_known_z || (fbp == zbp && zmsk && fbp != 0u);
            if (is_z_alias_target && !tme && !abe && !ate && !date && fbmsk == 0u &&
                (ptype == GsPrimType::SPRITE || ptype == GsPrimType::TRIANGLE)) {
                const GsPsm target_zpsm = fbp_is_known_z ? impl_->known_zbp_psm[fbp] : zpsm;
                const GsVertex& v_last = verts[dc.first_vertex + dc.vertex_count - 1u];
                const float cz = extract_alias_clear_z(v_last, fpsm, target_zpsm);
                if (!impl_->frame_draws.empty() &&
                    impl_->frame_draws.back().is_z_clear_only &&
                    impl_->frame_draws.back().zbp == fbp) {
                    impl_->frame_draws.back().clear_z = cz;
                } else {
                    RecordedDraw rd{};
                    rd.zbp = fbp;
                    rd.is_z_clear_only = true;
                    rd.clear_z = cz;
                    impl_->frame_draws.push_back(rd);
                }
                continue;
            }

            // Detect PS2 PSMZ16/PSMZ16S -> PSMCT16/PSMCT16S Depth-to-Alpha Copy Pass
            // (e.g. COD3 Saint-Lo Depth-Fog Pass 4: 32 strips copying Z[15:8] into RT.a with fbmsk=0x7F073FFF)
            if (ptype == GsPrimType::SPRITE && tme && fst && !abe && !ate && !date &&
                (fpsm == GsPsm::PSMCT16 || fpsm == GsPsm::PSMCT16S) &&
                (fbmsk == 0x7F073FFFu || (fbmsk & 0x80F8F8F8u) == 0x000038F8u)) {
                const uint32_t tbp_d  = static_cast<uint32_t>(dc.ctx.tex0 & 0x3FFFu);
                const GsPsm    tpsm_d = static_cast<GsPsm>((dc.ctx.tex0 >> 20) & 0x3Fu);
                const bool src_is_z = (tpsm_d == GsPsm::PSMZ16 || tpsm_d == GsPsm::PSMZ16S ||
                                       tpsm_d == GsPsm::PSMZ24 || tpsm_d == GsPsm::PSMZ32);
                RtEntry* rtp_d = (fbp < GS_NUM_PAGES) ? impl_->rt_by_fbp[fbp] : nullptr;
                if (src_is_z && (tbp_d & 31u) == 0u && rtp_d &&
                    (rtp_d->fpsm == GsPsm::PSMCT32 || rtp_d->fpsm == GsPsm::PSMCT24)) {
                    const uint32_t src_zbp = tbp_d >> 5;
                    const bool src_z_known = (src_zbp < GS_NUM_PAGES) && impl_->known_zbp_valid[src_zbp];
                    if (src_z_known || src_zbp == zbp) {
                        const GsPsm src_zpsm = src_z_known ? impl_->known_zbp_psm[src_zbp] : zpsm;
                        const GsVertex& v0 = verts[dc.first_vertex];
                        const float x0 = static_cast<float>(v0.ix) * (1.0f / 16.0f);
                        const float u0 = static_cast<float>(v0.u)  * (1.0f / 16.0f);
                        const uint8_t shift = (u0 < x0) ? 8u : 16u;
                        if (!impl_->frame_draws.empty() &&
                            impl_->frame_draws.back().is_depth_to_alpha &&
                            impl_->frame_draws.back().fbp == fbp &&
                            impl_->frame_draws.back().zbp == src_zbp &&
                            impl_->frame_draws.back().d2a_shift == shift) {
                            rtp_d->alpha_idx_valid = true;
                            continue; // Deduplicate all 32 strips into ONE fullscreen GPU pass!
                        }
                        RecordedDraw rd{};
                        rd.fbp = fbp;
                        rd.zbp = src_zbp;
                        rd.zpsm = src_zpsm;
                        rd.is_depth_to_alpha = true;
                        rd.d2a_shift = shift;
                        impl_->frame_draws.push_back(rd);
                        rtp_d->alpha_idx_valid = true;
                        rtp_d->last_gpu_write_seq = ++impl_->write_seq;
                        ++impl_->frame_stat_draws;
                        continue;
                    }
                }
            }

            // PS2 framebuffer width is strictly fbw*64; never let an unclipped SCISSOR sentinel (1023/2047) bloat RT size!
            const uint32_t rt_w = fbw ? std::clamp(fbw * 64u, 64u, 2048u)
                                      : std::clamp(scx1 + 1u, 64u, 2048u);
            uint32_t rt_h = 448u;
            if (scy1 < 512u) {
                rt_h = std::clamp(scy1 + 1u, 64u, 512u);
            } else {
                RtEntry* rtp_ex = (fbp < GS_NUM_PAGES) ? impl_->rt_by_fbp[fbp] : nullptr;
                if (rtp_ex) {
                    // Preserve active RT's true screen height (e.g. 448/224) instead of letting unclipped
                    // SCISSOR=1023/2047 offscreen vertices bloat 4K RT/depth memory & fill!
                    rt_h = rtp_ex->native_h;
                } else if (cur_disp.fbp == fbp && cur_disp.height >= 224u && cur_disp.height <= 512u) {
                    rt_h = cur_disp.height;
                } else {
                    float max_y = 0.0f;
                    const GsVertex* sv_scan = verts + dc.first_vertex;
                    for (uint32_t vi = 0; vi < dc.vertex_count; ++vi) {
                        const float vy = static_cast<float>(sv_scan[vi].iy) * (1.0f / 16.0f);
                        if (vy > max_y && vy <= 512.0f) max_y = vy;
                    }
                    uint32_t est_h = static_cast<uint32_t>(std::ceil(max_y));
                    if (est_h == 0u) est_h = 448u;
                    est_h = (est_h + 31u) & ~31u;
                    rt_h = std::clamp(est_h, 64u, 512u);
                }
            }
            // Clamp unclipped/tall RTs against physical PS2 VRAM span to the next RT/Z-buffer page!
            if (scy1 >= 512u || rt_h > 448u) {
                uint32_t next_page = 512u;
                for (const auto& [rfbp, r_ent] : impl_->rt_pool) {
                    (void)r_ent;
                    if (rfbp > fbp && rfbp < next_page) next_page = rfbp;
                }
                for (uint32_t zi = 0; zi < impl_->known_zbp_count; ++zi) {
                    const uint32_t kzbp = impl_->known_zbp_list[zi];
                    if (kzbp > fbp && kzbp < next_page) next_page = kzbp;
                }
                if (next_page < 512u) {
                    const uint32_t page_h  = (fpsm == GsPsm::PSMCT16 || fpsm == GsPsm::PSMCT16S) ? 64u : 32u;
                    const uint32_t pages_x = std::max<uint32_t>(1u, fbw ? fbw : ((rt_w + 63u) / 64u));
                    const uint32_t max_phys_h = ((next_page - fbp) / pages_x) * page_h;
                    if (max_phys_h >= 224u && rt_h > max_phys_h) {
                        rt_h = max_phys_h;
                    }
                }
            }

            const uint32_t tw   = std::min<uint32_t>(static_cast<uint32_t>((dc.ctx.tex0 >> 26) & 0xFu), 10u);
            const uint32_t th   = std::min<uint32_t>(static_cast<uint32_t>((dc.ctx.tex0 >> 30) & 0xFu), 10u);
            const uint32_t tex_w = 1u << tw;
            const uint32_t tex_h = 1u << th;
            const bool     tcc  = ((dc.ctx.tex0 >> 34) & 1u) != 0;
            const uint32_t tfx  = static_cast<uint32_t>((dc.ctx.tex0 >> 35) & 3u);

            const uint32_t lcm  = static_cast<uint32_t>(dc.ctx.tex1 & 1u);
            const uint32_t mxl  = std::min<uint32_t>(static_cast<uint32_t>((dc.ctx.tex1 >> 2) & 7u), 6u);
            const uint32_t mmag = static_cast<uint32_t>((dc.ctx.tex1 >> 5) & 1u);
            const uint32_t mmin = static_cast<uint32_t>((dc.ctx.tex1 >> 6) & 7u);
            const uint32_t lodl = static_cast<uint32_t>((dc.ctx.tex1 >> 19) & 3u);
            const int32_t  kraw = static_cast<int32_t>((dc.ctx.tex1 >> 32) & 0xFFFu);
            const int32_t  ksgn = (kraw & 0x800) ? (kraw | ~0xFFF) : kraw;

            const uint32_t wms  = static_cast<uint32_t>(dc.ctx.clamp & 3u);
            const uint32_t wmt  = static_cast<uint32_t>((dc.ctx.clamp >> 2) & 3u);
            const uint32_t minu = static_cast<uint32_t>((dc.ctx.clamp >> 4) & 0x3FFu);
            const uint32_t maxu = static_cast<uint32_t>((dc.ctx.clamp >> 14) & 0x3FFu);
            const uint32_t minv = static_cast<uint32_t>((dc.ctx.clamp >> 24) & 0x3FFu);
            const uint32_t maxv = static_cast<uint32_t>((dc.ctx.clamp >> 34) & 0x3FFu);

            const uint32_t ba  = static_cast<uint32_t>(dc.ctx.alpha & 3u);
            const uint32_t bb  = static_cast<uint32_t>((dc.ctx.alpha >> 2) & 3u);
            const uint32_t bc  = static_cast<uint32_t>((dc.ctx.alpha >> 4) & 3u);
            const uint32_t bd  = static_cast<uint32_t>((dc.ctx.alpha >> 6) & 3u);
            const uint32_t fix = static_cast<uint32_t>((dc.ctx.alpha >> 32) & 0xFFu);

            // Exact PS2 ALPHA algebraic identity folding:
            //   ((Cs - 0) * 128) / 128 + 0 == Cs  (COD3's 202 opaque base world draws!)
            //   ((A - A) * C) / 128 + Cs == Cs    (no-op blend!)
            //   ((Cs - Cd) * 128) / 128 + Cd == Cs
            if (abe && !dc.pabe &&
                ((ba == 0u && bb == 2u && bc == 2u && fix == 0x80u && bd == 2u) ||
                 (ba == bb && bd == 0u) ||
                 (ba == 0u && bb == 1u && bc == 2u && fix == 0x80u && bd == 1u))) {
                abe = false;
            }

            bool self_fb = false;
            int32_t rtt_src_fbp = -1;
            float rt_uv_sx = 1.0f, rt_uv_sy = 1.0f;
            bool tex_alpha_le_128 = true;
            uint8_t tex_min_a = 0;
            uint8_t tex_max_a = 255;
            uint8_t tex_first_valid_mip = 0;
            uint8_t rtt_clut_mode = 0;
            bool rtt_use_alpha_idx_r8 = false;
            id<MTLTexture> clut_tex = nil;
            id<MTLTexture> tex = impl_->white_tex;
            if (tme) {
                const uint64_t t0_masked = dc.ctx.tex0 & kTex0TexMask;
                const uint64_t t1_masked = dc.ctx.tex1 & kTex1TexMask;
                if (batch_tex_valid &&
                    dc.clut_snap_id == batch_clut_snap_id &&
                    t0_masked == batch_tex0 && t1_masked == batch_tex1 &&
                    dc.ctx.miptbp1 == batch_mip1 && dc.ctx.miptbp2 == batch_mip2 &&
                    dc.texa == batch_texa && (((t0_masked >> 55) & 1u) == 0u)) {
                    tex = batch_tex;
                    tex_alpha_le_128 = batch_tex_alpha_le_128;
                    tex_min_a = batch_tex_min_a;
                    tex_max_a = batch_tex_max_a;
                    tex_first_valid_mip = batch_tex_first_valid_mip;
                    ++impl_->frame_stat_tex_hits;
                } else {
                    tex = impl_->resolve_texture(gs, dc, fbp, self_fb, rtt_src_fbp,
                                                 rt_uv_sx, rt_uv_sy, tex_alpha_le_128,
                                                 tex_min_a, tex_max_a,
                                                 tex_first_valid_mip,
                                                 rtt_clut_mode, rtt_use_alpha_idx_r8, clut_tex);
                    if (rtt_src_fbp < 0 && rtt_clut_mode == 0u) {
                        batch_tex_valid = true;
                        batch_clut_snap_id = dc.clut_snap_id;
                        batch_tex0 = t0_masked;
                        batch_tex1 = t1_masked;
                        batch_mip1 = dc.ctx.miptbp1;
                        batch_mip2 = dc.ctx.miptbp2;
                        batch_texa = dc.texa;
                        batch_tex  = tex;
                        batch_tex_alpha_le_128 = tex_alpha_le_128;
                        batch_tex_min_a = tex_min_a;
                        batch_tex_max_a = tex_max_a;
                        batch_tex_first_valid_mip = tex_first_valid_mip;
                    } else {
                        batch_tex_valid = false;
                    }
                }
            }

            const uint32_t z_mask = z_mask_for_psm(zpsm);
            const float z_inv = 1.0f / static_cast<float>(z_max_for_psm(zpsm));
            const uint32_t u_idx = static_cast<uint32_t>(impl_->frame_uniforms.size());
            const uint32_t eff_rt_scale = impl_->effective_rt_scale(fbp, fbw, rt_w, rt_h, cur_disp.fbp);

            GsDrawUniform uni{};
            uni.inv_rt_w  = 1.0f / static_cast<float>(rt_w);
            uni.inv_rt_h  = 1.0f / static_cast<float>(rt_h);
            uni.tex_w     = static_cast<float>(tex_w);
            uni.tex_h     = static_cast<float>(tex_h);
            uni.inv_tex_w = 1.0f / uni.tex_w;
            uni.inv_tex_h = 1.0f / uni.tex_h;
            uni.uv_clamp_min_x = 0.0f;
            uni.uv_clamp_min_y = 0.0f;
            uni.uv_clamp_max_x = 1.0f;
            uni.uv_clamp_max_y = 1.0f;
            uni.rt_uv_scale_x = rt_uv_sx;
            uni.rt_uv_scale_y = rt_uv_sy;
            uni.fog_r = static_cast<float>(dc.fogcol & 0xFFu) * (1.0f / 255.0f);
            uni.fog_g = static_cast<float>((dc.fogcol >> 8) & 0xFFu) * (1.0f / 255.0f);
            uni.fog_b = static_cast<float>((dc.fogcol >> 16) & 0xFFu) * (1.0f / 255.0f);
            uni.fog_a = 1.0f;

            uint32_t flags = 0;
            if (tme) flags |= F_TME;
            if (fst) flags |= F_FST;
            if (fge) flags |= F_FGE;
            if (abe) flags |= F_ABE;
            if (ate) flags |= F_ATE;
            if (date) flags |= F_DATE;
            if (datm) flags |= F_DATM;
            if (tcc) flags |= F_TCC;
            if (dc.colclamp) flags |= F_COLCLAMP;
            if (dc.pabe) flags |= F_PABE;
            if (dc.ctx.fba & 1u) flags |= F_FBA;
            if (ptype == GsPrimType::SPRITE) flags |= F_IS_SPRITE;
            // Only enable shader gradient/aniso path when draw can actually use AF (skips wasted dfdx/dfdy on 2D/UI/non-mip!)
            if (impl_->cfg.anisotropy > 1 && tme && rtt_clut_mode == 0u && (ptype != GsPrimType::SPRITE) &&
                !lcm && (mxl > 0u) && (mmin >= 4u) && (wms < 2u) && (wmt < 2u)) {
                flags |= F_USE_ANISO;
            }
            if (mmag != 0u) flags |= F_BILINEAR_MAG;
            if (mmin == 1u || mmin >= 4u) flags |= F_BILINEAR_MIN;
            if (rtt_use_alpha_idx_r8) flags |= F_RTT_CLUT_R8;
            flags |= (static_cast<uint32_t>(tex_first_valid_mip) & 7u) << 17;

            uni.flags = flags;
            uni.modes = (tfx & 3u) | ((wms & 3u) << 2) | ((wmt & 3u) << 4) |
                        ((atst & 7u) << 6) | ((afail & 3u) << 9) |
                        ((static_cast<uint32_t>(dc.scanmsk) & 3u) << 11) |
                        ((mxl & 7u) << 13) | ((lcm & 1u) << 16) |
                        ((lodl & 3u) << 17) | ((mmin & 7u) << 19) |
                        ((aref & 0xFFu) << 22) |
                        ((static_cast<uint32_t>(rtt_clut_mode) & 3u) << 30);
            uni.blend = (ba & 3u) | ((bb & 3u) << 2) | ((bc & 3u) << 4) | ((bd & 3u) << 6) | ((fix & 0xFFu) << 8);
            uni.fbmsk = fbmsk;
            uni.region_u = (minu & 0xFFFFu) | ((maxu & 0xFFFFu) << 16);
            uni.region_v = (minv & 0xFFFFu) | ((maxv & 0xFFFFu) << 16);
            uni.lod_k = static_cast<float>(ksgn) * (1.0f / 16.0f);
            uni.rt_scale = static_cast<float>(eff_rt_scale);

            uint32_t first_out_v = static_cast<uint32_t>(impl_->active_vert_count);
            const GsVertex* sv = verts + dc.first_vertex;

            auto pack_rgba = [](uint8_t r, uint8_t g, uint8_t b, uint8_t a) -> uint32_t {
                return static_cast<uint32_t>(r) | (static_cast<uint32_t>(g) << 8) |
                       (static_cast<uint32_t>(b) << 16) | (static_cast<uint32_t>(a) << 24);
            };
            auto make_gv = [&](const GsVertex& v, uint32_t color_rgba, float z_override = -1.0f, float fog_override = -1.0f) -> GsGpuVertex {
                GsGpuVertex g;
                g.pos_x    = static_cast<float>(v.ix) * (1.0f / 16.0f);
                g.pos_y    = static_cast<float>(v.iy) * (1.0f / 16.0f);
                g.z_norm   = (z_override >= 0.0f) ? z_override : (static_cast<float>(v.z & z_mask) * z_inv);
                g.rgba     = color_rgba;
                g.s        = v.s;
                g.t        = v.t;
                g.q        = v.q;
                g.u        = static_cast<float>(v.u) * (1.0f / 16.0f);
                g.v        = static_cast<float>(v.v) * (1.0f / 16.0f);
                g.fog      = (fog_override >= 0.0f) ? fog_override : (static_cast<float>(v.fog) * (1.0f / 255.0f));
                g.draw_idx = u_idx;
                g.pad0     = 0;
                return g;
            };

            uint8_t out_prim_kind = 3; // Triangles
            bool is_clear = false;
            float cr = 0, cg = 0, cb = 0, ca = 0, cz = 0;
            uint8_t wm_idx = 0;
            bool hw_fbmsk_ok = false;
            if (fbmsk == 0u) {
                wm_idx = 0; hw_fbmsk_ok = true;
            } else if (fbmsk == 0xFF000000u) {
                wm_idx = 1; hw_fbmsk_ok = true;
            } else if (fbmsk == 0x00FFFFFFu) {
                wm_idx = 2; hw_fbmsk_ok = true;
            } else if (fbmsk == 0xFFFFFFFFu) {
                wm_idx = 3; hw_fbmsk_ok = true;
            }
            // Fold min_vert_a / max_vert_a tracking directly into the vertex conversion loop!
            uint8_t min_vert_a = 255u;
            uint8_t max_vert_a = 0u;

            // PS2 GS hardware edge DDA uses signed 16-bit 12.4 vertex deltas ([-2048.0, +2047.9375] px):
            // real GS hardware silently drops any primitive whose X or Y span exceeds 0x7FFF subpixels.
            constexpr int32_t kMaxGsPrimSpan = 0x7FFF;
            uint32_t out_vcount = 0;
            if (ptype == GsPrimType::SPRITE) {
                const uint32_t nsprites = dc.vertex_count / 2u;
                const uint32_t max_vcount = nsprites * 6u;
                if (max_vcount == 0) continue;
                // Detect single- or multi-strip full-screen opaque untextured clear sprites (fast TBDR LoadActionClear!)
                if (nsprites >= 1u && nsprites <= 64u && !tme && !abe && !ate && !date && fbmsk == 0u &&
                    (!zte || ztst == 1u) && scx0 == 0u && scy0 == 0u &&
                    (scx1 + 1u) >= rt_w && (scy1 + 1u) >= rt_h) {
                    const uint8_t  ref_r = sv[1].r, ref_g = sv[1].g, ref_b = sv[1].b, ref_a = sv[1].a;
                    const uint32_t ref_z = sv[1].z & z_mask;
                    bool same_color_z = true;
                    const float rw_f = static_cast<float>(rt_w);
                    const float rh_f = static_cast<float>(rt_h);
                    struct ClrSpan { float a, b; };
                    ClrSpan x_sp[64]; uint32_t nx_sp = 0;
                    ClrSpan y_sp[64]; uint32_t ny_sp = 0;
                    float max_y_seen = 0.0f;
                    for (uint32_t s = 0; s < nsprites; ++s) {
                        const GsVertex& a = sv[s * 2u];
                        const GsVertex& b = sv[s * 2u + 1u];
                        if (std::abs(static_cast<int64_t>(a.ix) - static_cast<int64_t>(b.ix)) > kMaxGsPrimSpan ||
                            std::abs(static_cast<int64_t>(a.iy) - static_cast<int64_t>(b.iy)) > kMaxGsPrimSpan) {
                            continue;
                        }
                        if (b.r != ref_r || b.g != ref_g || b.b != ref_b || b.a != ref_a || (b.z & z_mask) != ref_z) {
                            same_color_z = false;
                            break;
                        }
                        const float x0 = static_cast<float>(std::min(a.ix, b.ix)) * (1.0f / 16.0f);
                        const float x1 = static_cast<float>(std::max(a.ix, b.ix)) * (1.0f / 16.0f);
                        const float y0 = static_cast<float>(std::min(a.iy, b.iy)) * (1.0f / 16.0f);
                        const float y1 = static_cast<float>(std::max(a.iy, b.iy)) * (1.0f / 16.0f);
                        if (y1 > max_y_seen) max_y_seen = y1;
                        if (y0 <= 0.0f && y1 >= rh_f) x_sp[nx_sp++] = ClrSpan{x0, x1};
                        if (x0 <= 0.0f && x1 >= rw_f) y_sp[ny_sp++] = ClrSpan{y0, y1};
                    }
                    auto spans_cover = [](ClrSpan* sp, uint32_t n, float lim) noexcept -> bool {
                        if (n == 0u) return false;
                        if (n == 1u) return sp[0].a <= 0.0f && sp[0].b >= lim;
                        std::sort(sp, sp + n, [](const ClrSpan& u, const ClrSpan& v) { return u.a < v.a; });
                        float cur = 0.0f;
                        for (uint32_t k = 0; k < n; ++k) {
                            if (sp[k].a > cur + 0.0625f) return false;
                            if (sp[k].b > cur) cur = sp[k].b;
                        }
                        return cur >= lim;
                    };
                    if (same_color_z && (scy1 < 512u || max_y_seen >= 224.0f) &&
                        (spans_cover(x_sp, nx_sp, rw_f) || spans_cover(y_sp, ny_sp, rh_f))) {
                        is_clear = true;
                        cr = static_cast<float>(ref_r) * (1.0f / 255.0f);
                        cg = static_cast<float>(ref_g) * (1.0f / 255.0f);
                        cb = static_cast<float>(ref_b) * (1.0f / 255.0f);
                        ca = static_cast<float>(ref_a) * (1.0f / 255.0f);
                        cz = static_cast<float>(ref_z) * z_inv;
                    }
                }
                // For single FST sprite with linear filter at scale > 1, clamp UV strictly inside sprite bounds
                if (nsprites == 1 && tme && fst && eff_rt_scale > 1u && (mmag != 0u || mmin == 1u || mmin >= 4u)) {
                    const float u0 = static_cast<float>(sv[0].u) * (1.0f / 16.0f);
                    const float v0 = static_cast<float>(sv[0].v) * (1.0f / 16.0f);
                    const float u1 = static_cast<float>(sv[1].u) * (1.0f / 16.0f);
                    const float v1 = static_cast<float>(sv[1].v) * (1.0f / 16.0f);
                    const float lo_u = std::min(u0, u1) + 0.5f;
                    const float hi_u = std::max(u0, u1) - 0.5f;
                    const float lo_v = std::min(v0, v1) + 0.5f;
                    const float hi_v = std::max(v0, v1) - 0.5f;
                    if (hi_u > lo_u && hi_v > lo_v) {
                        uni.flags |= F_CLAMP_SPRITE_UV;
                        uni.uv_clamp_min_x = lo_u * uni.inv_tex_w;
                        uni.uv_clamp_min_y = lo_v * uni.inv_tex_h;
                        uni.uv_clamp_max_x = hi_u * uni.inv_tex_w;
                        uni.uv_clamp_max_y = hi_v * uni.inv_tex_h;
                    }
                }
                GsGpuVertex* dst_base = impl_->alloc_active_verts(max_vcount, first_out_v);
                if (!dst_base) continue;
                GsGpuVertex* dst = dst_base;
                for (uint32_t s = 0; s < nsprites; ++s) {
                    const GsVertex& a = sv[s * 2u];
                    const GsVertex& b = sv[s * 2u + 1u];
                    if (std::abs(static_cast<int64_t>(a.ix) - static_cast<int64_t>(b.ix)) > kMaxGsPrimSpan ||
                        std::abs(static_cast<int64_t>(a.iy) - static_cast<int64_t>(b.iy)) > kMaxGsPrimSpan) {
                        continue;
                    }
                    if (b.a < min_vert_a) min_vert_a = b.a;
                    if (b.a > max_vert_a) max_vert_a = b.a;
                    // Per PS2 GS spec, SPRITE uses v1's color, Q, Z, and fog for all 4 corners
                    const uint32_t c_flat = pack_rgba(b.r, b.g, b.b, b.a);
                    const float z_flat = static_cast<float>(b.z & z_mask) * z_inv;
                    const float f_flat = static_cast<float>(b.fog) * (1.0f / 255.0f);

                    GsGpuVertex tl = make_gv(a, c_flat, z_flat, f_flat);
                    GsGpuVertex br = make_gv(b, c_flat, z_flat, f_flat);
                    tl.q = br.q;
                    GsGpuVertex tr = tl;
                    tr.pos_x = br.pos_x; tr.s = br.s; tr.u = br.u;
                    GsGpuVertex bl = br;
                    bl.pos_x = tl.pos_x; bl.s = tl.s; bl.u = tl.u;

                    dst[0] = tl; dst[1] = tr; dst[2] = bl;
                    dst[3] = tr; dst[4] = br; dst[5] = bl;
                    dst += 6;
                }
                out_vcount = static_cast<uint32_t>(dst - dst_base);
                if (out_vcount < max_vcount) {
                    impl_->active_vert_count = first_out_v + out_vcount;
                }
                if (out_vcount == 0u) continue;
            } else if (ptype == GsPrimType::TRIANGLE) {
                const uint32_t ntris = dc.vertex_count / 3u;
                const uint32_t max_vcount = ntris * 3u;
                if (max_vcount == 0) continue;
                GsGpuVertex* dst_base = impl_->alloc_active_verts(max_vcount, first_out_v);
                if (!dst_base) continue;
                GsGpuVertex* dst = dst_base;
                const bool check_stq = tme && !fst;
                auto write_gv_direct = [&](GsGpuVertex& g, const GsVertex& v, uint32_t rgba) noexcept {
                    g.pos_x    = static_cast<float>(v.ix) * (1.0f / 16.0f);
                    g.pos_y    = static_cast<float>(v.iy) * (1.0f / 16.0f);
                    g.z_norm   = static_cast<float>(v.z & z_mask) * z_inv;
                    g.rgba     = rgba;
                    g.s        = v.s;
                    g.t        = v.t;
                    g.q        = v.q;
                    g.u        = static_cast<float>(v.u) * (1.0f / 16.0f);
                    g.v        = static_cast<float>(v.v) * (1.0f / 16.0f);
                    g.fog      = static_cast<float>(v.fog) * (1.0f / 255.0f);
                    g.draw_idx = u_idx;
                    g.pad0     = 0;
                };
                constexpr int32_t kMaxUnwrappedGsCoord = 32768 << 4; // +/-32768 px guard against VU1 FTOI4 saturation overflow
                for (uint32_t t = 0; t < ntris; ++t) {
                    const GsVertex& v0 = sv[t * 3u];
                    const GsVertex& v1 = sv[t * 3u + 1u];
                    const GsVertex& v2 = sv[t * 3u + 2u];
                    const bool has_unwrapped_32 = ((v0.pad_[0] | v1.pad_[0] | v2.pad_[0]) != 0u);
                    if (!has_unwrapped_32) {
                        const int32_t min_x = std::min(v0.ix, std::min(v1.ix, v2.ix));
                        const int32_t max_x = std::max(v0.ix, std::max(v1.ix, v2.ix));
                        const int32_t min_y = std::min(v0.iy, std::min(v1.iy, v2.iy));
                        const int32_t max_y = std::max(v0.iy, std::max(v1.iy, v2.iy));
                        if ((max_x - min_x) > kMaxGsPrimSpan || (max_y - min_y) > kMaxGsPrimSpan) {
                            continue;
                        }
                    } else {
                        // Unwrapped 32-bit PACKED VU1 coords: reject only true FTOI4 saturation / extreme coords,
                        // letting Metal's native FP32 hardware clipper clip valid wide-FOV triangles cleanly!
                        if (std::abs(v0.ix) > kMaxUnwrappedGsCoord || std::abs(v0.iy) > kMaxUnwrappedGsCoord ||
                            std::abs(v1.ix) > kMaxUnwrappedGsCoord || std::abs(v1.iy) > kMaxUnwrappedGsCoord ||
                            std::abs(v2.ix) > kMaxUnwrappedGsCoord || std::abs(v2.iy) > kMaxUnwrappedGsCoord) {
                            continue;
                        }
                    }
                    if (check_stq) {
                        const float min_q = std::min(v0.q, std::min(v1.q, v2.q));
                        const float max_q = std::max(v0.q, std::max(v1.q, v2.q));
                        if (min_q < 0.0f || (min_q <= 0.0f && max_q > 0.0f) ||
                            (has_unwrapped_32 && min_q <= 0.0f) ||
                            !std::isfinite(v0.s) || !std::isfinite(v0.t) || !std::isfinite(v0.q) ||
                            !std::isfinite(v1.s) || !std::isfinite(v1.t) || !std::isfinite(v1.q) ||
                            !std::isfinite(v2.s) || !std::isfinite(v2.t) || !std::isfinite(v2.q)) {
                            continue;
                        }
                    }
                    const uint8_t tri_min_a = iip ? std::min(v0.a, std::min(v1.a, v2.a)) : v2.a;
                    const uint8_t tri_max_a = iip ? std::max(v0.a, std::max(v1.a, v2.a)) : v2.a;
                    if (tri_min_a < min_vert_a) min_vert_a = tri_min_a;
                    if (tri_max_a > max_vert_a) max_vert_a = tri_max_a;
                    const uint32_t c2 = pack_rgba(v2.r, v2.g, v2.b, v2.a);
                    const uint32_t c0 = iip ? pack_rgba(v0.r, v0.g, v0.b, v0.a) : c2;
                    const uint32_t c1 = iip ? pack_rgba(v1.r, v1.g, v1.b, v1.a) : c2;
                    write_gv_direct(dst[0], v0, c0);
                    write_gv_direct(dst[1], v1, c1);
                    write_gv_direct(dst[2], v2, c2);
                    dst += 3;
                }
                out_vcount = static_cast<uint32_t>(dst - dst_base);
                if (out_vcount < max_vcount) {
                    impl_->active_vert_count = first_out_v + out_vcount;
                }
                if (out_vcount == 0u) continue;
            } else if (ptype == GsPrimType::LINE) {
                out_prim_kind = 1;
                const uint32_t nlines = dc.vertex_count / 2u;
                const uint32_t max_vcount = nlines * 2u;
                if (max_vcount == 0) continue;
                GsGpuVertex* dst_base = impl_->alloc_active_verts(max_vcount, first_out_v);
                if (!dst_base) continue;
                GsGpuVertex* dst = dst_base;
                for (uint32_t l = 0; l < nlines; ++l) {
                    const GsVertex& v0 = sv[l * 2u];
                    const GsVertex& v1 = sv[l * 2u + 1u];
                    if (std::abs(static_cast<int64_t>(v0.ix) - static_cast<int64_t>(v1.ix)) > kMaxGsPrimSpan ||
                        std::abs(static_cast<int64_t>(v0.iy) - static_cast<int64_t>(v1.iy)) > kMaxGsPrimSpan) {
                        continue;
                    }
                    const uint8_t lmin = iip ? std::min(v0.a, v1.a) : v1.a;
                    const uint8_t lmax = iip ? std::max(v0.a, v1.a) : v1.a;
                    if (lmin < min_vert_a) min_vert_a = lmin;
                    if (lmax > max_vert_a) max_vert_a = lmax;
                    const uint32_t c1 = pack_rgba(v1.r, v1.g, v1.b, v1.a);
                    const uint32_t c0 = iip ? pack_rgba(v0.r, v0.g, v0.b, v0.a) : c1;
                    dst[0] = make_gv(v0, c0);
                    dst[1] = make_gv(v1, c1);
                    dst += 2;
                }
                out_vcount = static_cast<uint32_t>(dst - dst_base);
                if (out_vcount < max_vcount) {
                    impl_->active_vert_count = first_out_v + out_vcount;
                }
                if (out_vcount == 0u) continue;
            } else {
                out_prim_kind = 0; // POINT
                out_vcount = dc.vertex_count;
                if (out_vcount == 0) continue;
                GsGpuVertex* dst = impl_->alloc_active_verts(out_vcount, first_out_v);
                if (!dst) continue;
                for (uint32_t p = 0; p < dc.vertex_count; ++p) {
                    const GsVertex& v0 = sv[p];
                    if (v0.a < min_vert_a) min_vert_a = v0.a;
                    if (v0.a > max_vert_a) max_vert_a = v0.a;
                    dst[p] = make_gv(v0, pack_rgba(v0.r, v0.g, v0.b, v0.a));
                }
            }

            // Tight fragment-alpha interval folding [min_out_a, max_out_a]:
            // Proves ATST always-pass or always-fail from vertex+texture alpha bounds, promoting
            // Late-Z / split_afail_z draws to single-pass Early-Z with 100% bit-exactness!
            if (ate && min_vert_a <= max_vert_a) {
                uint32_t min_out_a = 0u, max_out_a = 255u;
                if (!tme || !tcc) {
                    min_out_a = min_vert_a;
                    max_out_a = max_vert_a;
                } else if (tfx == 1u || tfx == 3u) { // DECAL / HIGHLIGHT2
                    min_out_a = tex_min_a;
                    max_out_a = tex_max_a;
                } else if (tfx == 0u) { // MODULATE: clamp(rint((tex.a * vert.a) / 128), 0, 255)
                    min_out_a = std::min<uint32_t>(255u, (static_cast<uint32_t>(tex_min_a) * min_vert_a) >> 7);
                    max_out_a = std::min<uint32_t>(255u, (static_cast<uint32_t>(tex_max_a) * max_vert_a + 127u) >> 7);
                } else { // HIGHLIGHT: clamp(tex.a + vert.a, 0, 255)
                    min_out_a = std::min<uint32_t>(255u, static_cast<uint32_t>(tex_min_a) + min_vert_a);
                    max_out_a = std::min<uint32_t>(255u, static_cast<uint32_t>(tex_max_a) + max_vert_a);
                }
                bool all_pass = false, all_fail = false;
                switch (atst) {
                    case 2u: all_pass = (max_out_a < aref);  all_fail = (min_out_a >= aref); break;
                    case 3u: all_pass = (max_out_a <= aref); all_fail = (min_out_a > aref);  break;
                    case 4u: all_pass = (min_out_a == aref && max_out_a == aref);
                             all_fail = (max_out_a < aref || min_out_a > aref); break;
                    case 5u: all_pass = (min_out_a >= aref); all_fail = (max_out_a < aref);  break;
                    case 6u: all_pass = (min_out_a > aref);  all_fail = (max_out_a <= aref); break;
                    case 7u: all_pass = (max_out_a < aref || min_out_a > aref);
                             all_fail = (min_out_a == aref && max_out_a == aref); break;
                    default: break;
                }
                if (all_pass) {
                    ate = false;
                    uni.flags &= ~F_ATE;
                } else if (all_fail) {
                    if (afail == 0u) {
                        impl_->active_vert_count = first_out_v;
                        continue;
                    }
                    ate = false;
                    uni.flags &= ~F_ATE;
                    if (afail == 1u) {
                        zmsk = true;
                    } else if (afail == 2u) {
                        fbmsk = 0xFFFFFFFFu;
                        uni.fbmsk = fbmsk;
                        wm_idx = 3u;
                        hw_fbmsk_ok = true;
                    } else if (afail == 3u) {
                        fbmsk |= 0xFF000000u;
                        uni.fbmsk = fbmsk;
                        zmsk = true;
                        hw_fbmsk_ok = false;
                        if (fbmsk == 0xFF000000u) { wm_idx = 1u; hw_fbmsk_ok = true; }
                        else if (fbmsk == 0xFFFFFFFFu) { wm_idx = 3u; hw_fbmsk_ok = true; }
                    }
                }
            }

            // Hardware-exact PS2 AFAIL=1 (FB_ONLY) and AFAIL=3 (RGB_ONLY) Z-write suppression:
            // When ATE=1 and ZMSK=0, split into Pass 1 (Color only, zwrite=false) + Pass 2 (Z-only,
            // ColorWriteMaskNone, AFAIL=KEEP so ONLY alpha-passing pixels update the depth buffer!).
            const bool split_afail_z = ate && !zmsk && (afail == 1u || afail == 3u);
            const GsDrawUniform uni_orig = uni;
            bool pass1_ate = ate;
            if (split_afail_z && afail == 1u) {
                // FB_ONLY writes RGB+A regardless of ATST -> disable ATE on Pass 1 so Early-Z/HW-blend stays active!
                uni.flags &= ~F_ATE;
                pass1_ate = false;
            }
            impl_->frame_uniforms.push_back(uni);

            // Pick fastest TBDR shader family (minimizing Tile-SRAM framebuffer-fetch interlocks!):
            //   0 = opaque Early-Z HSR       1 = Late-Z alpha-test/scanmask
            //   2 = Tile-SRAM prog (Late-Z)  9 = Tile-SRAM prog (Early-Z HSR!)
            //   3/4 = HW Additive            5/6 = HW Dual-Source Alpha   7/8 = HW Subtractive
            //   10/11 = HW Dual-Source RevSub-Scale ((Cd - Cs) * (C/128))
            //   14 = Specialized 3D Opaque MODULATE + HW Aniso (minimal VGPRs for 4K!)
            //   wm_idx: 0=All, 1=RGB (fbmsk=0xFF000000), 2=Alpha (0x00FFFFFF), 3=None (0xFFFFFFFF)
            const bool has_discard = pass1_ate || dc.scanmsk >= 2u;
            const uint8_t prog_pso = (!has_discard && !date) ? 9 : 2;
            uint8_t pso_kind = has_discard ? 1 : 0;
            const bool need_tile_dst = date || !hw_fbmsk_ok || (pass1_ate && (afail == 2u || afail == 3u));
            if (need_tile_dst) {
                pso_kind = prog_pso;
                wm_idx = 0; // Tile-SRAM shader enforces bit-exact u.fbmsk across all channels
            } else if (wm_idx == 2 || wm_idx == 3) {
                // RGB masked out (Alpha-only or Z-only): PS2 ABE only blends RGB!
                pso_kind = has_discard ? 1 : 0;
            } else if (abe) {
                pso_kind = prog_pso;
                if (!dc.pabe && dc.colclamp && (bc == 0u || bc == 2u)) {
                    if (ba == 0u && bb == 2u && bd == 1u) {
                        // Additive: Cs * (C/128) + Cd -> exact for all C in [0..255]!
                        pso_kind = has_discard ? 4 : 3;
                    } else if (ba == 2u && bb == 0u && bd == 1u) {
                        // Subtractive: Cd - Cs * (C/128) -> exact for all C in [0..255]!
                        pso_kind = has_discard ? 8 : 7;
                    } else if ((ba == 0u && bb == 1u && bd == 1u) || (ba == 1u && bb == 0u && bd == 2u)) {
                        // Dual-Source Alpha (Cs-Cd)*(C/128)+Cd OR RevSub-Scale (Cd-Cs)*(C/128): exact when C <= 0x80!
                        bool c_le_128 = false;
                        if (bc == 2u) {
                            c_le_128 = (fix <= 0x80u);
                        } else if (!tme) {
                            c_le_128 = (max_vert_a <= 0x80u);
                        } else if (tfx == 1u) { // DECAL
                            c_le_128 = tcc ? tex_alpha_le_128 : (max_vert_a <= 0x80u);
                        } else if (tfx == 0u) { // MODULATE: (tex.a * vert.a) / 128 <= 128 if vert.a <= 0x40!
                            c_le_128 = tcc ? ((tex_alpha_le_128 && max_vert_a <= 0x80u) || max_vert_a <= 0x40u)
                                           : (max_vert_a <= 0x80u);
                        }
                        if (c_le_128) {
                            if (ba == 0u) {
                                pso_kind = has_discard ? 6 : 5;
                            } else {
                                pso_kind = has_discard ? 11 : 10;
                            }
                        }
                    }
                }
                if (pso_kind == 2 || pso_kind == 9) wm_idx = 0;
            }
            uint8_t fast_3d_mod = 0u;
            if (tme && !fst && tfx == 0u && rtt_clut_mode == 0u &&
                (uni.flags & F_CLAMP_SPRITE_UV) == 0u && wms < 2u && wmt < 2u &&
                mmag != 0u && rt_uv_sx == 1.0f && rt_uv_sy == 1.0f) {
                if ((uni.flags & F_USE_ANISO) != 0u) {
                    fast_3d_mod = 1u;
                } else if (mxl == 0u && (mmin == 1u || mmin >= 4u)) {
                    fast_3d_mod = 2u;
                }
            }
            if (pso_kind == 0u && fast_3d_mod == 1u) {
                pso_kind = 14u;
            }

            RecordedDraw rd{};
            rd.fbp           = fbp;
            rd.fbw           = fbw;
            rd.fpsm          = fpsm;
            rd.zbp           = zbp;
            rd.zpsm          = zpsm;
            rd.rt_native_w   = rt_w;
            rd.rt_native_h   = rt_h;
            rd.sc_x0         = scx0;
            rd.sc_y0         = scy0;
            rd.sc_x1         = scx1;
            rd.sc_y1         = scy1;
            rd.first_vertex  = first_out_v;
            rd.vertex_count  = out_vcount;
            rd.uniform_idx   = u_idx;
            rd.prim_kind     = out_prim_kind;
            rd.pso_kind      = pso_kind;
            rd.wm_idx        = wm_idx;
            rd.ztst          = static_cast<uint8_t>(ztst & 3u);
            rd.zwrite        = split_afail_z ? false : !zmsk;
            rd.wm_u_clamp    = (wms != 0u) ? 1u : 0u;
            rd.wm_v_clamp    = (wmt != 0u) ? 1u : 0u;
            rd.is_clear      = is_clear;
            rd.clear_r       = cr;
            rd.clear_g       = cg;
            rd.clear_b       = cb;
            rd.clear_a       = ca;
            rd.clear_z       = cz;
            rd.clear_has_z   = !zmsk;
            rd.self_feedback = self_fb;
            rd.self_fb_preserves_alpha = self_fb && (rtt_clut_mode != 0u) && ((fbmsk & 0xFF000000u) == 0xFF000000u);
            rd.rtt_use_alpha_idx_r8 = rtt_use_alpha_idx_r8;
            rd.fast_3d_mod = fast_3d_mod;
            rd.rtt_src_fbp   = rtt_src_fbp;
            rd.tex           = tex;
            rd.clut_tex      = clut_tex;
            impl_->frame_draws.push_back(rd);

            if (split_afail_z) {
                uint32_t z_first_v = 0;
                GsGpuVertex* z_dst = impl_->alloc_active_verts(out_vcount, z_first_v);
                if (z_dst && impl_->active_vptr) {
                    const uint32_t u_idx_z = static_cast<uint32_t>(impl_->frame_uniforms.size());
                    GsDrawUniform uni_z = uni_orig;
                    uni_z.flags &= ~F_ABE;
                    uni_z.modes &= ~(3u << 9); // AFAIL = 0 (KEEP): discard on alpha fail so Z is NOT written!
                    impl_->frame_uniforms.push_back(uni_z);
                    const GsGpuVertex* src_gv = impl_->active_vptr + first_out_v;
                    for (uint32_t vi = 0; vi < out_vcount; ++vi) {
                        z_dst[vi] = src_gv[vi];
                        z_dst[vi].draw_idx = u_idx_z;
                    }
                    RecordedDraw rd_z = rd;
                    rd_z.first_vertex = z_first_v;
                    rd_z.uniform_idx  = u_idx_z;
                    rd_z.pso_kind     = date ? 2u : 1u;
                    rd_z.wm_idx       = 3u; // MTLColorWriteMaskNone (Z-only pass)
                    rd_z.zwrite       = true;
                    rd_z.is_clear     = false;
                    impl_->frame_draws.push_back(rd_z);
                    ++impl_->frame_stat_draws;
                    impl_->frame_stat_verts += out_vcount;
                }
            }

            // Ensure RT exists and stamp GPU write sequence + exact pixel scale so RTT/present consumers stay coherent
            RtEntry& rt = impl_->get_or_create_rt(fbp, fbw, fpsm, rt_w, rt_h, cur_disp.fbp);
            if ((fbmsk & 0xFF000000u) != 0xFF000000u) {
                rt.alpha_idx_valid = false; // Alpha channel modified -> invalidate R8 depth-index sidecar
            }
            const uint32_t eff_vp_w = std::min<uint32_t>(rt_w * rt.rt_scale, rt.scaled_w);
            const uint32_t eff_vp_h = std::min<uint32_t>(rt_h * rt.rt_scale, rt.scaled_h);
            rt.eff_sx = static_cast<float>(eff_vp_w) / static_cast<float>(std::max(rt_w, 1u));
            rt.eff_sy = static_cast<float>(eff_vp_h) / static_cast<float>(std::max(rt_h, 1u));
            rt.last_gpu_write_seq = ++impl_->write_seq;

            ++impl_->frame_stat_draws;
            impl_->frame_stat_verts += out_vcount;
        }
    }
}

void MetalRenderer::present_frame(const Gs& gs, const GsDisplayInfo& disp) {
    if (!impl_ || !impl_->initialized) return;
    if (impl_->paused.load(std::memory_order_acquire)) {
        impl_->frame_draws.clear();
        impl_->active_vert_count = 0;
        impl_->frame_uniforms.clear();
        impl_->frame_uploads.clear();
        impl_->frame_staging.clear();
        if (impl_->slot_acquired) {
            impl_->slot_acquired = false;
            impl_->active_vptr = nullptr;
            dispatch_semaphore_signal(impl_->in_flight_sem);
        }
        return;
    }

    const auto t_enc0 = std::chrono::steady_clock::now();

    @autoreleasepool {
        impl_->acquire_active_slot();
        RingSlot& slot = impl_->ring[impl_->ring_idx];

        const size_t vbytes = impl_->active_vert_count * sizeof(GsGpuVertex);
        const size_t ubytes = impl_->frame_uniforms.size() * sizeof(GsDrawUniform);
        const size_t sbytes = impl_->frame_staging.size();
        impl_->ensure_ring_slot(slot, std::max<size_t>(vbytes, 64u),
                                      std::max<size_t>(ubytes, 64u), sbytes);

        id<MTLCommandBuffer> cb = [impl_->queue commandBuffer];
        const bool alloc_ok = (cb != nil) &&
                              (vbytes == 0 || (slot.vbuf != nil && slot.vbuf.contents != nil)) &&
                              (ubytes == 0 || (slot.ubuf != nil && slot.ubuf.contents != nil)) &&
                              (sbytes == 0 || (slot.staging != nil && slot.staging.contents != nil));
        if (!alloc_ok) {
            log_msg(LogLevel::Error, "metal", "Frame allocation/commandBuffer OOM; dropping frame safely");
            impl_->frame_draws.clear();
            impl_->active_vert_count = 0;
            impl_->active_vptr = nullptr;
            impl_->slot_acquired = false;
            impl_->frame_uniforms.clear();
            impl_->frame_uploads.clear();
            impl_->frame_staging.clear();
            dispatch_semaphore_signal(impl_->in_flight_sem);
            return;
        }
        // Advance ring_idx & mark slot handed off to cb (completedHandler signals in_flight_sem!)
        impl_->ring_idx = (impl_->ring_idx + 1) % kMaxInFlight;
        impl_->slot_acquired = false;

        // Exact liveness check: returns true ONLY when a non-R8 RTT sample of src_fbp actually
        // consumes src_rt.color_tex.a (PSMT8H/4H, ATE, PABE, ABE with C=As, or propagated into a
        // destination RT whose alpha is later read via DATE/Cd.a/RTT) — ignores pure-RGB bloom downsamples!
        auto draw_reads_dst_alpha = [&](const RecordedDraw& d) noexcept -> bool {
            if (d.uniform_idx >= impl_->frame_uniforms.size()) return false;
            const GsDrawUniform& du = impl_->frame_uniforms[d.uniform_idx];
            if ((du.flags & F_DATE) != 0u) return true;
            if ((du.flags & F_ABE) != 0u && (((du.blend >> 4) & 3u) == 1u) &&
                (du.fbmsk & 0x00FFFFFFu) != 0x00FFFFFFu) {
                return true;
            }
            return false;
        };

        auto rtt_draw_reads_src_alpha = [&](size_t idx, uint32_t src_fbp) noexcept -> bool {
            const RecordedDraw& f = impl_->frame_draws[idx];
            if (f.rtt_src_fbp != static_cast<int32_t>(src_fbp) || f.rtt_use_alpha_idx_r8) return false;
            if (f.uniform_idx >= impl_->frame_uniforms.size()) return true;
            const GsDrawUniform& fu = impl_->frame_uniforms[f.uniform_idx];
            if (((fu.modes >> 30) & 3u) != 0u) return true; // PSMT8H / PSMT4HL / PSMT4HH reads alpha!
            if ((fu.flags & F_TCC) == 0u) return false;     // TCC=0 ignores texture alpha completely
            if ((fu.flags & F_ATE) != 0u) return true;
            if ((fu.flags & F_ABE) != 0u && (((fu.flags & F_PABE) != 0u) || (((fu.blend >> 4) & 3u) == 0u))) {
                return true;
            }
            if ((fu.fbmsk & 0xFF000000u) == 0xFF000000u) return false;
            const uint32_t dst_fbp = f.fbp;
            for (size_t m = idx + 1u; m < impl_->frame_draws.size(); ++m) {
                const RecordedDraw& g = impl_->frame_draws[m];
                if (g.is_z_clear_only || g.skip_fused) continue;
                if (g.is_depth_to_alpha) { if (g.fbp == dst_fbp) break; continue; }
                if (g.fbp == dst_fbp) {
                    if (g.is_clear) break;
                    if (draw_reads_dst_alpha(g)) return true;
                }
                if (g.rtt_src_fbp == static_cast<int32_t>(dst_fbp) && !g.rtt_use_alpha_idx_r8) {
                    if (g.uniform_idx >= impl_->frame_uniforms.size()) return true;
                    const GsDrawUniform& gu = impl_->frame_uniforms[g.uniform_idx];
                    if (((gu.modes >> 30) & 3u) != 0u) return true;
                    if ((gu.flags & F_TCC) != 0u) {
                        if ((gu.flags & F_ATE) != 0u) return true;
                        if ((gu.flags & F_ABE) != 0u &&
                            (((gu.flags & F_PABE) != 0u) || (((gu.blend >> 4) & 3u) == 0u))) {
                            return true;
                        }
                    }
                }
            }
            return false;
        };

        // Exact gap-free full-RT coverage check for sprite-strip draws (e.g. COD3's 16 vertical fog strips):
        // when true, a fused Pass 4+5 draw can also write exact Z[15:8] into RT.a across 100% of pixels,
        // eliminating BOTH pso_depth_to_r8 AND pso_depth_to_alpha even when later bloom reads RT.a!
        auto draw_covers_full_rt = [&](const RecordedDraw& f, const RtEntry& rt) noexcept -> bool {
            if (f.sc_x0 != 0u || f.sc_y0 != 0u ||
                f.sc_x1 + 1u < rt.native_w || f.sc_y1 + 1u < rt.native_h) {
                return false;
            }
            if (f.prim_kind != 3u || f.vertex_count == 0u || (f.vertex_count % 6u) != 0u) return false;
            if (f.uniform_idx >= impl_->frame_uniforms.size()) return false;
            if ((impl_->frame_uniforms[f.uniform_idx].flags & F_IS_SPRITE) == 0u) return false;
            if (static_cast<size_t>(f.first_vertex) + f.vertex_count > impl_->active_vert_count || !impl_->active_vptr) return false;

            const uint32_t nsprites = f.vertex_count / 6u;
            if (nsprites == 0u || nsprites > 64u) return false;
            const float rw = static_cast<float>(rt.native_w);
            const float rh = static_cast<float>(rt.native_h);
            const GsGpuVertex* fv = impl_->active_vptr + f.first_vertex;

            struct Span { float a, b; };
            Span x_spans[64]; uint32_t nx = 0;
            Span y_spans[64]; uint32_t ny = 0;
            for (uint32_t s = 0; s < nsprites; ++s) {
                const GsGpuVertex& tl = fv[s * 6u + 0u];
                const GsGpuVertex& br = fv[s * 6u + 4u];
                const float x0 = std::min(tl.pos_x, br.pos_x);
                const float x1 = std::max(tl.pos_x, br.pos_x);
                const float y0 = std::min(tl.pos_y, br.pos_y);
                const float y1 = std::max(tl.pos_y, br.pos_y);
                if (y0 <= 0.5f && y1 >= rh - 0.5f) {
                    x_spans[nx++] = Span{x0, x1};
                }
                if (x0 <= 0.5f && x1 >= rw - 0.5f) {
                    y_spans[ny++] = Span{y0, y1};
                }
            }
            auto covers = [](Span* sp, uint32_t n, float limit) noexcept -> bool {
                if (n == 0u) return false;
                std::sort(sp, sp + n, [](const Span& u, const Span& v) { return u.a < v.a; });
                float cur = 0.0f;
                for (uint32_t si = 0; si < n; ++si) {
                    if (sp[si].a > cur + 0.5f) return false;
                    if (sp[si].b > cur) cur = sp[si].b;
                }
                return cur >= limit - 0.5f;
            };
            return covers(x_spans, nx, rw) || covers(y_spans, ny, rh);
        };

        // Fuse Pass 4 (depth_to_alpha) directly into Pass 5 (PSMT8H depth-fog PSO 12 HW Alpha / PSO 13 Prog)
        // BEFORE uploading frame_uniforms to GPU: eliminates Pass 4 encoder, R8Unorm sidecar DRAM,
        // pso_depth_to_alpha mirror (via bit-25 dual-source alpha write-through when later bloom reads RT.a!),
        // AND Pass 5 Depth32Float attachment load!
        for (size_t i = 0; i < impl_->frame_draws.size(); ++i) {
            RecordedDraw& d4 = impl_->frame_draws[i];
            if (!d4.is_depth_to_alpha) continue;
            RtEntry* rt4 = (d4.fbp < GS_NUM_PAGES) ? impl_->rt_by_fbp[d4.fbp] : nullptr;
            if (!rt4 || !rt4->color_tex) continue;

            bool need_color_alpha_mirror = false;
            bool zbp_modified = false;
            bool all_consumers_fusible = true;
            uint32_t consumer_count = 0;
            size_t   sole_consumer_idx = 0;
            size_t   first_mirror_reader_idx = std::numeric_limits<size_t>::max();
            bool alpha_overwritten = false;
            bool alpha_modified_before_consumer = false;
            for (size_t k = i + 1u; k < impl_->frame_draws.size(); ++k) {
                const RecordedDraw& f = impl_->frame_draws[k];
                if (f.is_z_clear_only) {
                    if (f.zbp == d4.zbp) zbp_modified = true;
                    continue;
                }
                if (f.is_depth_to_alpha) {
                    if (f.fbp == d4.fbp) break;
                    continue;
                }
                if (f.fbp == d4.fbp && f.is_clear) break;

                if (!alpha_overwritten && f.rtt_src_fbp == static_cast<int32_t>(d4.fbp) && f.rtt_use_alpha_idx_r8) {
                    ++consumer_count;
                    sole_consumer_idx = k;
                    const bool f_has_date = (f.uniform_idx < impl_->frame_uniforms.size()) &&
                                            ((impl_->frame_uniforms[f.uniform_idx].flags & F_DATE) != 0u);
                    if (zbp_modified || f.zwrite || f.fbp != d4.fbp ||
                        f.self_feedback || f_has_date || f.uniform_idx >= impl_->frame_uniforms.size()) {
                        all_consumers_fusible = false;
                        break;
                    }
                    continue;
                }

                bool reads_a = rtt_draw_reads_src_alpha(k, d4.fbp);
                if (!reads_a && f.fbp == d4.fbp && draw_reads_dst_alpha(f)) {
                    reads_a = true;
                }
                if (reads_a && first_mirror_reader_idx == std::numeric_limits<size_t>::max()) {
                    need_color_alpha_mirror = true;
                    first_mirror_reader_idx = k;
                }

                if (f.zbp == d4.zbp && (f.zwrite || (f.is_clear && f.clear_has_z))) {
                    zbp_modified = true;
                }
                if (f.fbp == d4.fbp && f.uniform_idx < impl_->frame_uniforms.size()) {
                    if ((impl_->frame_uniforms[f.uniform_idx].fbmsk & 0xFF000000u) != 0xFF000000u) {
                        if (consumer_count == 0u) alpha_modified_before_consumer = true;
                        alpha_overwritten = true;
                    }
                }
            }

            bool can_fuse = all_consumers_fusible && consumer_count > 0u;
            bool fuse_with_alpha_mirror = false;
            if (can_fuse && need_color_alpha_mirror) {
                const RecordedDraw& fc = impl_->frame_draws[sole_consumer_idx];
                const bool fc_wm_ok = (fc.pso_kind == 5u || fc.pso_kind == 6u) ? (fc.wm_idx == 1u) : true;
                if (consumer_count == 1u &&
                    !alpha_modified_before_consumer &&
                    sole_consumer_idx < first_mirror_reader_idx &&
                    fc_wm_ok &&
                    draw_covers_full_rt(fc, *rt4)) {
                    fuse_with_alpha_mirror = true;
                } else {
                    can_fuse = false;
                }
            }

            if (can_fuse) {
                const uint32_t zpsm_code = (d4.zpsm == GsPsm::PSMZ24) ? 0u :
                    ((d4.zpsm == GsPsm::PSMZ16 || d4.zpsm == GsPsm::PSMZ16S) ? 1u : 2u);
                const uint32_t mirror_bit = fuse_with_alpha_mirror ? (1u << 25) : 0u;
                for (size_t k = i + 1u; k < impl_->frame_draws.size(); ++k) {
                    RecordedDraw& f = impl_->frame_draws[k];
                    if (f.is_z_clear_only) continue;
                    if (f.is_depth_to_alpha) {
                        if (f.fbp == d4.fbp) break;
                        continue;
                    }
                    if (f.fbp == d4.fbp && f.is_clear) break;
                    if (f.rtt_src_fbp == static_cast<int32_t>(d4.fbp) && f.rtt_use_alpha_idx_r8) {
                        GsDrawUniform& fu = impl_->frame_uniforms[f.uniform_idx];
                        // Check if this fused depth-fog consumer maps UVs 1:1 to screen pixels (e.g. COD3's 16 strips):
                        // if so, set bit 26 (F_D2A_IDENTITY_UV) so the shader skips ALL UV/wrap/scoord math!
                        uint32_t id_uv_bit = 0u;
                        if ((fu.flags & F_IS_SPRITE) != 0u && (fu.flags & F_CLAMP_SPRITE_UV) == 0u &&
                            ((fu.modes >> 2) & 3u) < 2u && ((fu.modes >> 4) & 3u) < 2u &&
                            f.vertex_count > 0u && (f.vertex_count % 6u) == 0u &&
                            impl_->active_vptr != nullptr &&
                            static_cast<size_t>(f.first_vertex) + f.vertex_count <= impl_->active_vert_count) {
                            const bool fst_f = (fu.flags & F_FST) != 0u;
                            const float inv_rw = 1.0f / static_cast<float>(std::max(rt4->native_w, 1u));
                            const float inv_rh = 1.0f / static_cast<float>(std::max(rt4->native_h, 1u));
                            const GsGpuVertex* fv = impl_->active_vptr + f.first_vertex;
                            bool all_id = true;
                            for (uint32_t vi = 0; vi < f.vertex_count; vi += 2u) {
                                const float qv = (fst_f || fv[vi].q == 0.0f) ? 1.0f : fv[vi].q;
                                const float ux = (fst_f ? (fv[vi].u * fu.inv_tex_w) : (fv[vi].s / qv)) * fu.rt_uv_scale_x;
                                const float uy = (fst_f ? (fv[vi].v * fu.inv_tex_h) : (fv[vi].t / qv)) * fu.rt_uv_scale_y;
                                const float sx = fv[vi].pos_x * inv_rw;
                                const float sy = fv[vi].pos_y * inv_rh;
                                if (std::abs(ux - sx) > 0.002f || std::abs(uy - sy) > 0.002f) {
                                    all_id = false;
                                    break;
                                }
                            }
                            if (all_id) id_uv_bit = (1u << 26);
                        }
                        fu.blend = (fu.blend & 0xFFFFu) |
                                   ((static_cast<uint32_t>(d4.d2a_shift) & 31u) << 16) |
                                   ((zpsm_code & 3u) << 21) |
                                   ((static_cast<uint32_t>(f.ztst) & 3u) << 23) |
                                   mirror_bit | id_uv_bit;
                        if (f.pso_kind == 5u || f.pso_kind == 6u) {
                            f.pso_kind = 12u; // gs_fs_depth_fog_hw_alpha (Dual-Source HW Alpha, depthless!)
                            if (fuse_with_alpha_mirror) f.wm_idx = 0u; // Write both fogged RGB & exact Z[15:8] alpha!
                        } else {
                            f.pso_kind = 13u; // gs_fs_depth_fog_prog (Tile-SRAM Prog, depthless!)
                            f.wm_idx   = 0u;  // Tile-SRAM shader enforces bit-exact u.fbmsk & alpha mirror
                        }
                        f.ztst                 = 1u;  // ALWAYS -> depthless pass (no depthAttachment!)
                        f.zwrite               = false;
                        f.rtt_direct_depth_fog = true;
                        f.rtt_depth_zbp        = d4.zbp;
                        f.rtt_use_alpha_idx_r8 = false;
                        f.rtt_src_fbp          = -1;
                        if (fuse_with_alpha_mirror) break;
                    }
                    if (f.fbp == d4.fbp && f.uniform_idx < impl_->frame_uniforms.size()) {
                        if ((impl_->frame_uniforms[f.uniform_idx].fbmsk & 0xFF000000u) != 0xFF000000u) {
                            break;
                        }
                    }
                }
                d4.skip_fused = true;
                d4.is_depth_to_alpha = false;
                rt4->alpha_idx_valid = false; // R8 sidecar was elided; never allow stale cross-frame read
            }
        }

        // Vertices were written directly into slot.vbuf.contents during submit_draws (ZERO 4-6 MB memcpy!)
        if (ubytes > 0) std::memcpy(slot.ubuf.contents, impl_->frame_uniforms.data(), ubytes);
        if (sbytes > 0) std::memcpy(slot.staging.contents, impl_->frame_staging.data(), sbytes);

        // ====================================================================
        // Unified Retained Command Buffer: Uploads + Coalesced 4K TBDR + Present
        // ====================================================================

        if (!impl_->frame_uploads.empty()) {
            id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
            for (const PendingTexUpload& up : impl_->frame_uploads) {
                [blit copyFromBuffer:slot.staging
                        sourceOffset:up.staging_offset
                   sourceBytesPerRow:up.bytes_per_row
                 sourceBytesPerImage:up.bytes_per_row * up.height
                          sourceSize:MTLSizeMake(up.width, up.height, 1)
                           toTexture:up.tex
                    destinationSlice:0
                    destinationLevel:up.mip_level
                   destinationOrigin:MTLOriginMake(0, 0, 0)];
            }
            [blit endEncoding];
        }

        // Hoist independent offscreen RTT pre-pass (e.g. COD3 shadow/env RT 0x150) ahead of
        // a depthless skybox prefix on the main framebuffer so skybox + 3D world fuse into ONE 4K TBDR pass!
        {
            const size_t n = impl_->frame_draws.size();
            size_t a0 = 0;
            while (a0 < n && impl_->frame_draws[a0].is_z_clear_only) ++a0;
            if (a0 < n && !impl_->frame_draws[a0].is_depth_to_alpha && !impl_->frame_draws[a0].skip_fused &&
                !impl_->frame_draws[a0].rtt_direct_depth_fog) {
                const uint32_t sky_fbp = impl_->frame_draws[a0].fbp;
                size_t a1 = a0;
                bool sky_depthless = true;
                while (a1 < n) {
                    const RecordedDraw& d = impl_->frame_draws[a1];
                    if (d.is_z_clear_only || d.is_depth_to_alpha || d.skip_fused || d.rtt_direct_depth_fog || d.fbp != sky_fbp) break;
                    if ((d.is_clear && d.clear_has_z) || d.ztst != 1u || d.zwrite) {
                        sky_depthless = false;
                        break;
                    }
                    ++a1;
                }
                if (sky_depthless && a1 > a0 && a1 < n &&
                    !impl_->frame_draws[a1].is_z_clear_only &&
                    !impl_->frame_draws[a1].is_depth_to_alpha &&
                    !impl_->frame_draws[a1].skip_fused &&
                    !impl_->frame_draws[a1].rtt_direct_depth_fog &&
                    impl_->frame_draws[a1].fbp != sky_fbp) {
                    const uint32_t off_fbp = impl_->frame_draws[a1].fbp;
                    size_t b1 = a1;
                    bool indep = true;
                    while (b1 < n) {
                        const RecordedDraw& d = impl_->frame_draws[b1];
                        if (d.is_z_clear_only || d.is_depth_to_alpha || d.skip_fused || d.rtt_direct_depth_fog || d.fbp != off_fbp) break;
                        if (d.rtt_src_fbp == static_cast<int32_t>(sky_fbp)) { indep = false; break; }
                        ++b1;
                    }
                    if (indep && b1 > a1) {
                        for (size_t k = a0; k < a1; ++k) {
                            if (impl_->frame_draws[k].rtt_src_fbp == static_cast<int32_t>(off_fbp)) {
                                indep = false;
                                break;
                            }
                        }
                        // Only hoist if the next non-z-clear draw after B returns to sky_fbp!
                        size_t after = b1;
                        while (after < n && impl_->frame_draws[after].is_z_clear_only) ++after;
                        if (indep && after < n && !impl_->frame_draws[after].is_depth_to_alpha &&
                            !impl_->frame_draws[after].skip_fused &&
                            impl_->frame_draws[after].fbp == sky_fbp) {
                            std::rotate(impl_->frame_draws.begin() + static_cast<ptrdiff_t>(a0),
                                        impl_->frame_draws.begin() + static_cast<ptrdiff_t>(a1),
                                        impl_->frame_draws.begin() + static_cast<ptrdiff_t>(b1));
                        }
                    }
                }
            }
        }

        // Fold read-only GEQUAL depth tests immediately following a 0.0 Reverse-Z clear (e.g. COD3 Pass 9 HUD):
        // Since in.pos.z >= 0.0 is ALWAYS true and nothing writes depth, folding ztst=2 -> 1 (ALWAYS) and
        // sliding the z-clear after those depthless draws lets Pass 8 (viewmodel) + Pass 9 (HUD) fuse into ONE 4K pass!
        {
            const size_t n = impl_->frame_draws.size();
            for (size_t i = 0; i < n; ++i) {
                if (!impl_->frame_draws[i].is_z_clear_only || impl_->frame_draws[i].clear_z != 0.0f) continue;
                const uint32_t czbp = impl_->frame_draws[i].zbp;
                size_t j = i + 1u;
                bool any_folded = false;
                bool ok = true;
                while (j < n) {
                    const RecordedDraw& d = impl_->frame_draws[j];
                    if (d.skip_fused) { ++j; continue; }
                    if (d.is_z_clear_only) {
                        if (d.zbp == czbp) break;
                        ++j; continue;
                    }
                    if (d.is_depth_to_alpha && d.zbp == czbp) { ok = false; break; }
                    if (d.rtt_direct_depth_fog && d.rtt_depth_zbp == czbp) { ok = false; break; }
                    if (d.is_clear && d.clear_has_z && d.zbp == czbp) break;
                    if (d.zbp == czbp) {
                        if (d.zwrite || (d.ztst != 1u && d.ztst != 2u)) { ok = false; break; }
                        if (d.ztst == 2u) any_folded = true;
                    }
                    ++j;
                }
                if (ok && any_folded && j > i + 1u) {
                    for (size_t k = i + 1u; k < j; ++k) {
                        RecordedDraw& d = impl_->frame_draws[k];
                        if (!d.is_z_clear_only && !d.skip_fused && d.zbp == czbp && d.ztst == 2u) {
                            d.ztst = 1u; // ALWAYS
                        }
                    }
                    // Slide the z-clear marker past the now-depthless draws [i+1 .. j) so the preceding pass absorbs them!
                    std::rotate(impl_->frame_draws.begin() + static_cast<ptrdiff_t>(i),
                                impl_->frame_draws.begin() + static_cast<ptrdiff_t>(i + 1u),
                                impl_->frame_draws.begin() + static_cast<ptrdiff_t>(j));
                    i = j - 1u;
                }
            }
        }

        auto apply_z_clear = [&](uint32_t zbp_c, float cz_val) {
            impl_->pending_zbp_clear[zbp_c] = static_cast<double>(cz_val);
            for (auto& [dkey, dent] : impl_->depth_pool) {
                (void)dkey;
                if (dent.zbp == zbp_c) {
                    dent.pending_clear = true;
                    dent.pending_clear_z = static_cast<double>(cz_val);
                }
            }
        };

        size_t di = 0;
        while (di < impl_->frame_draws.size()) {
            const RecordedDraw& d0 = impl_->frame_draws[di];
            if (d0.skip_fused) {
                ++di;
                continue;
            }
            if (d0.is_z_clear_only) {
                apply_z_clear(d0.zbp, d0.clear_z);
                ++di;
                continue;
            }
            if (d0.is_depth_to_alpha) {
                auto rit_d = impl_->rt_pool.find(d0.fbp);
                if (rit_d != impl_->rt_pool.end() && rit_d->second.color_tex) {
                    RtEntry& rt = rit_d->second;
                    DepthEntry& de = impl_->get_or_create_depth(d0.zbp, rt.fbw, rt.scaled_w, rt.scaled_h);
                    if (de.depth_tex) {
                        DepthToAlphaUniform d2a{};
                        d2a.z_max = static_cast<float>(z_max_for_psm(d0.zpsm));
                        d2a.shift = d0.d2a_shift;

                        // Fast-path: render depth byte into dedicated R8Unorm sidecar (LoadActionDontCare,
                        // ZERO rt.color_tex load/store, ZERO 33 MB self-feedback blit in Pass 5!).
                        impl_->ensure_alpha_idx_tex(rt);
                        if (rt.alpha_idx_tex) {
                            MTLRenderPassDescriptor* drp = [MTLRenderPassDescriptor renderPassDescriptor];
                            drp.colorAttachments[0].texture = rt.alpha_idx_tex;
                            drp.colorAttachments[0].loadAction = MTLLoadActionDontCare;
                            drp.colorAttachments[0].storeAction = MTLStoreActionStore;
                            id<MTLRenderCommandEncoder> denc = [cb renderCommandEncoderWithDescriptor:drp];
                            [denc setViewport:MTLViewport{0.0, 0.0, static_cast<double>(rt.scaled_w), static_cast<double>(rt.scaled_h), 0.0, 1.0}];
                            [denc setRenderPipelineState:impl_->pso_depth_to_r8];
                            [denc setFragmentBytes:&d2a length:sizeof(d2a) atIndex:0];
                            [denc setFragmentTexture:de.depth_tex atIndex:0];
                            [denc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
                            [denc endEncoding];
                        }

                        // Only mirror into rt.color_tex.a if a subsequent draw before alpha overwrite
                        // explicitly reads rt.color_tex.a (via DATE or non-R8 RTT read).
                        bool need_color_alpha_mirror = false;
                        for (size_t k = di + 1u; k < impl_->frame_draws.size(); ++k) {
                            const RecordedDraw& f = impl_->frame_draws[k];
                            if (f.is_z_clear_only) continue;
                            if (f.is_depth_to_alpha) {
                                if (f.fbp == d0.fbp) break;
                                continue;
                            }
                            if (rtt_draw_reads_src_alpha(k, d0.fbp)) {
                                need_color_alpha_mirror = true;
                                break;
                            }
                            if (f.fbp == d0.fbp) {
                                if (f.is_clear) break;
                                if (draw_reads_dst_alpha(f)) {
                                    need_color_alpha_mirror = true;
                                    break;
                                }
                            }
                        }
                        if (need_color_alpha_mirror) {
                            MTLRenderPassDescriptor* drp = [MTLRenderPassDescriptor renderPassDescriptor];
                            drp.colorAttachments[0].texture = rt.color_tex;
                            drp.colorAttachments[0].loadAction = rt.initialized ? MTLLoadActionLoad : MTLLoadActionClear;
                            drp.colorAttachments[0].clearColor = MTLClearColorMake(0.0, 0.0, 0.0, 0.0);
                            drp.colorAttachments[0].storeAction = MTLStoreActionStore;
                            rt.initialized = true;
                            id<MTLRenderCommandEncoder> denc = [cb renderCommandEncoderWithDescriptor:drp];
                            [denc setViewport:MTLViewport{0.0, 0.0, static_cast<double>(rt.scaled_w), static_cast<double>(rt.scaled_h), 0.0, 1.0}];
                            [denc setRenderPipelineState:impl_->pso_depth_to_alpha];
                            [denc setFragmentBytes:&d2a length:sizeof(d2a) atIndex:0];
                            [denc setFragmentTexture:de.depth_tex atIndex:0];
                            [denc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
                            [denc endEncoding];
                        }
                    }
                }
                ++di;
                continue;
            }
            RtEntry& rt = impl_->get_or_create_rt(d0.fbp, d0.fbw, d0.fpsm, d0.rt_native_w, d0.rt_native_h, disp.fbp);

            // Pre-scan the coalesced render pass to determine exact depth usage, pass_zbp, and pass_end!
            // - Draws with (ztst==ALWAYS && !zwrite) touch NO depth buffer -> coalesce across zbp changes
            //   and allow completely depthless passes (saving 66 MB Depth32Float load+store at 4K!).
            // - is_z_clear_only does NOT split a pass when !pass_uses_depth or clearing another zbp!
            const size_t draw_start = d0.is_clear ? (di + 1u) : di;
            size_t pass_end = draw_start;
            bool pass_has_zbp = d0.is_clear && d0.clear_has_z;
            uint32_t pass_zbp = d0.zbp;
            bool pass_uses_depth = pass_has_zbp;
            const bool pass_has_self_fb = d0.self_feedback;
            bool pass_reads_zbp = d0.rtt_direct_depth_fog;
            uint32_t pass_read_zbp = d0.rtt_depth_zbp;
            while (pass_end < impl_->frame_draws.size()) {
                const RecordedDraw& d = impl_->frame_draws[pass_end];
                if (d.skip_fused) break; // Preserve exact pass boundary between 3D depth writer & fused depth-fog!
                if (d.is_z_clear_only) {
                    if (pass_uses_depth && d.zbp == pass_zbp) break;
                    if (pass_reads_zbp && d.zbp == pass_read_zbp) break;
                    ++pass_end;
                    continue;
                }
                if (d.is_depth_to_alpha || d.is_clear || d.fbp != d0.fbp) break;
                if (d.self_feedback && (!pass_has_self_fb ||
                    (pass_end > draw_start && (!d0.self_fb_preserves_alpha || !d.self_fb_preserves_alpha)))) break;
                const bool d_uses_depth = (d.ztst != 1u || d.zwrite);
                if (d.rtt_direct_depth_fog) {
                    if (pass_uses_depth && d.rtt_depth_zbp == pass_zbp) break;
                    if (pass_reads_zbp && d.rtt_depth_zbp != pass_read_zbp) break;
                    pass_reads_zbp = true;
                    pass_read_zbp = d.rtt_depth_zbp;
                }
                if (d_uses_depth) {
                    if (pass_reads_zbp && d.zbp == pass_read_zbp) break;
                    if (pass_has_zbp && d.zbp != pass_zbp) break;
                    pass_has_zbp = true;
                    pass_zbp = d.zbp;
                    pass_uses_depth = true;
                }
                ++pass_end;
                if (d.self_feedback && !d.self_fb_preserves_alpha) break;
            }

            // Apply any coalesced is_z_clear_only markers inside [draw_start..pass_end) before rp setup!
            for (size_t zk = draw_start; zk < pass_end; ++zk) {
                const RecordedDraw& zd = impl_->frame_draws[zk];
                if (zd.is_z_clear_only) {
                    apply_z_clear(zd.zbp, zd.clear_z);
                }
            }

            // Check if this 3D depth-writing pass can fuse in-tile with an immediately following
            // screen-identity (F_D2A_IDENTITY_UV) depth-fog pass via Memoryless R32Float color(1),
            // AND continue absorbing post-fog draws on the SAME (fbp, pass_zbp) (e.g. COD3 Pass 2!)
            // so Pass 1 + Depth-Fog + Pass 2 execute in ONE 4K TBDR pass with Memoryless Depth32F!
            bool pass_intile_depth_fog = false;
            size_t intile_fog_first_idx = std::numeric_limits<size_t>::max();
            bool pass_alpha_dead_before_fog = false;
            double pass_clear_z = 0.0;
            bool pass_depth_starts_clear = false;
            if (pass_uses_depth && !pass_has_self_fb && pass_end < impl_->frame_draws.size()) {
                DepthEntry& de_chk = impl_->get_or_create_depth(pass_zbp, d0.fbw, rt.scaled_w, rt.scaled_h);
                auto pz_chk = impl_->pending_zbp_clear.find(pass_zbp);
                if (d0.is_clear && d0.clear_has_z) {
                    pass_depth_starts_clear = true;
                    pass_clear_z = static_cast<double>(d0.clear_z);
                } else if (pz_chk != impl_->pending_zbp_clear.end()) {
                    pass_depth_starts_clear = true;
                    pass_clear_z = pz_chk->second;
                } else if (de_chk.pending_clear) {
                    pass_depth_starts_clear = true;
                    pass_clear_z = de_chk.pending_clear_z;
                } else if (!de_chk.initialized) {
                    pass_depth_starts_clear = true;
                    pass_clear_z = 0.0;
                }
                if (pass_depth_starts_clear) {
                    size_t k_fog = pass_end;
                    while (k_fog < impl_->frame_draws.size() && impl_->frame_draws[k_fog].skip_fused) {
                        ++k_fog;
                    }
                    if (k_fog < impl_->frame_draws.size()) {
                        const RecordedDraw& df = impl_->frame_draws[k_fog];
                        if (df.rtt_direct_depth_fog && df.rtt_depth_zbp == pass_zbp && df.fbp == d0.fbp &&
                            !df.self_feedback && df.uniform_idx < impl_->frame_uniforms.size() &&
                            ((impl_->frame_uniforms[df.uniform_idx].blend & (1u << 26)) != 0u) &&
                            impl_->ensure_tile_z_tex(rt.scaled_w, rt.scaled_h) != nil) {
                            pass_intile_depth_fog = true;
                            intile_fog_first_idx = k_fog;
                            // Prove RT.a is 100% dead for all pre-fog draws [draw_start .. k_fog):
                            // Neither any draw in [draw_start .. k_fog] reads dst.a, and df either
                            // overwrites 100% of RT.a via mirror_a or no later pass reads RT.a!
                            bool any_reads_dst_a = draw_reads_dst_alpha(df);
                            for (size_t q = draw_start; !any_reads_dst_a && q < k_fog; ++q) {
                                const RecordedDraw& dq = impl_->frame_draws[q];
                                if (dq.is_z_clear_only || dq.skip_fused) continue;
                                if (draw_reads_dst_alpha(dq)) any_reads_dst_a = true;
                            }
                            pass_alpha_dead_before_fog = !any_reads_dst_a;

                            pass_end = k_fog + 1u;
                            // Absorb consecutive screen-identity depth-fog draws AND subsequent post-fog
                            // draws on the same (d0.fbp, pass_zbp) (e.g. COD3 Pass 2 particles/decals!)
                            // so Pass 1 + Fog + Pass 2 run in ONE 4K TBDR pass with ZERO Z DRAM store!
                            while (pass_end < impl_->frame_draws.size()) {
                                const RecordedDraw& nx = impl_->frame_draws[pass_end];
                                if (nx.skip_fused) { ++pass_end; continue; }
                                if (nx.is_z_clear_only) {
                                    if (nx.zbp == pass_zbp) break; // Stop before Z clear of pass_zbp!
                                    ++pass_end;
                                    continue;
                                }
                                if (nx.is_depth_to_alpha || nx.is_clear || nx.fbp != d0.fbp || nx.self_feedback) break;
                                if (nx.rtt_direct_depth_fog) {
                                    if (nx.rtt_depth_zbp != pass_zbp ||
                                        nx.uniform_idx >= impl_->frame_uniforms.size() ||
                                        ((impl_->frame_uniforms[nx.uniform_idx].blend & (1u << 26)) == 0u)) {
                                        break;
                                    }
                                    ++pass_end;
                                    continue;
                                }
                                const bool nx_uses_z = (nx.ztst != 1u || nx.zwrite);
                                if (nx_uses_z && nx.zbp != pass_zbp) break;
                                ++pass_end;
                            }
                            // Apply any non-pass_zbp z-clears newly absorbed after k_fog
                            for (size_t zk = k_fog + 1u; zk < pass_end; ++zk) {
                                const RecordedDraw& zd = impl_->frame_draws[zk];
                                if (zd.is_z_clear_only) apply_z_clear(zd.zbp, zd.clear_z);
                            }
                        }
                    }
                }
            }

            // Handle self-feedback RTT draw by blitting RT -> feedback_tex before opening render pass
            id<MTLTexture> fb_copy = nil;
            if (d0.self_feedback) {
                impl_->ensure_feedback_tex(rt.scaled_w, rt.scaled_h);
                id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
                [blit copyFromTexture:rt.color_tex
                          sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
                           sourceSize:MTLSizeMake(rt.scaled_w, rt.scaled_h, 1)
                            toTexture:impl_->feedback_tex
                     destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
                [blit endEncoding];
                fb_copy = impl_->feedback_tex;
            }

            MTLRenderPassDescriptor* rp = [MTLRenderPassDescriptor renderPassDescriptor];
            rp.colorAttachments[0].texture = rt.color_tex;
            rp.colorAttachments[0].storeAction = MTLStoreActionStore;

            if (d0.is_clear) {
                rp.colorAttachments[0].loadAction = MTLLoadActionClear;
                rp.colorAttachments[0].clearColor = MTLClearColorMake(d0.clear_r, d0.clear_g, d0.clear_b, d0.clear_a);
                rt.initialized = true;
                ++di; // Clear consumed by LoadActionClear!
            } else {
                // If the first draw is a full-RT opaque overwrite (e.g. bloom blur pass), skip loading prior DRAM!
                bool full_rt_overwrite = false;
                if (rt.initialized && !d0.self_feedback && d0.uniform_idx < impl_->frame_uniforms.size()) {
                    const GsDrawUniform& u0 = impl_->frame_uniforms[d0.uniform_idx];
                    if ((u0.flags & (F_ABE | F_ATE | F_DATE)) == 0u && u0.fbmsk == 0u &&
                        !d0.rtt_direct_depth_fog && (!pass_uses_depth || d0.ztst == 1u) &&
                        draw_covers_full_rt(d0, rt)) {
                        full_rt_overwrite = true;
                    }
                }
                rp.colorAttachments[0].loadAction = full_rt_overwrite
                    ? MTLLoadActionDontCare
                    : (rt.initialized ? MTLLoadActionLoad : MTLLoadActionClear);
                rp.colorAttachments[0].clearColor = MTLClearColorMake(0.0, 0.0, 0.0, 0.0);
                rt.initialized = true;
            }

            if (pass_intile_depth_fog) {
                id<MTLTexture> tz = impl_->ensure_tile_z_tex(rt.scaled_w, rt.scaled_h);
                rp.colorAttachments[1].texture = tz;
                rp.colorAttachments[1].loadAction = MTLLoadActionClear;
                rp.colorAttachments[1].clearColor = MTLClearColorMake(pass_clear_z, 0.0, 0.0, 0.0);
                rp.colorAttachments[1].storeAction = MTLStoreActionDontCare;
            }

            if (pass_uses_depth) {
                DepthEntry& de = impl_->get_or_create_depth(pass_zbp, d0.fbw, rt.scaled_w, rt.scaled_h);
                auto pz = impl_->pending_zbp_clear.find(pass_zbp);
                if (pz != impl_->pending_zbp_clear.end()) {
                    de.pending_clear = true;
                    de.pending_clear_z = pz->second;
                    impl_->pending_zbp_clear.erase(pz);
                }
                bool depth_load_is_clear = false;
                double eff_clear_z = 0.0;
                if (d0.is_clear && d0.clear_has_z) {
                    eff_clear_z = static_cast<double>(d0.clear_z);
                    rp.depthAttachment.loadAction = MTLLoadActionClear;
                    rp.depthAttachment.clearDepth = eff_clear_z;
                    de.pending_clear = false;
                    de.initialized = true;
                    depth_load_is_clear = true;
                } else if (de.pending_clear) {
                    eff_clear_z = de.pending_clear_z;
                    rp.depthAttachment.loadAction = MTLLoadActionClear;
                    rp.depthAttachment.clearDepth = eff_clear_z;
                    de.pending_clear = false;
                    de.initialized = true;
                    depth_load_is_clear = true;
                } else {
                    rp.depthAttachment.loadAction = de.initialized ? MTLLoadActionLoad : MTLLoadActionClear;
                    rp.depthAttachment.clearDepth = 0.0;
                    depth_load_is_clear = !de.initialized;
                    de.initialized = true;
                }

                // Check whether ANY draw in this pass actually writes depth (or tests != GEQUAL/ALWAYS against 0.0)!
                bool pass_writes_depth = false;
                bool all_gequal_or_always = true;
                for (size_t q = di; q < pass_end; ++q) {
                    const RecordedDraw& dq = impl_->frame_draws[q];
                    if (dq.is_z_clear_only || dq.skip_fused) continue;
                    if (dq.zwrite) pass_writes_depth = true;
                    if (dq.ztst != 1u && dq.ztst != 2u) all_gequal_or_always = false;
                }

                // Exact read-only cleared-depth elision (e.g. COD3 Pass 9 HUD: zLoad=Clear(0.0), zwrite=0, ztst=GEQUAL):
                // Since in.pos.z >= 0.0 is ALWAYS true and nothing writes depth, skip depthAttachment completely
                // and preserve de.pending_clear = true (ZERO 26.5 MB 4K Depth32F store at end of frame!).
                if (!pass_intile_depth_fog && depth_load_is_clear && !pass_writes_depth &&
                    eff_clear_z == 0.0 && all_gequal_or_always) {
                    pass_uses_depth = false;
                    rp.depthAttachment.texture = nil;
                    rp.depthAttachment.loadAction = MTLLoadActionDontCare;
                    rp.depthAttachment.storeAction = MTLStoreActionDontCare;
                    de.pending_clear = true;
                    de.pending_clear_z = 0.0;
                    de.initialized = false;
                } else {
                    // Check if pass_zbp is provably overwritten by a clear before any later read in this frame
                    // -> legal Metal MTLStoreActionDontCare + MTLStorageModeMemoryless Depth (ZERO 4K Z DRAM!).
                    bool depth_dead_after_pass = false;
                    for (size_t k = pass_end; k < impl_->frame_draws.size(); ++k) {
                        const RecordedDraw& f = impl_->frame_draws[k];
                        if (f.skip_fused) continue;
                        if (f.is_z_clear_only) {
                            if (f.zbp == pass_zbp) { depth_dead_after_pass = true; break; }
                            continue;
                        }
                        if (f.is_depth_to_alpha) {
                            if (f.zbp == pass_zbp) break; // live reader
                            continue;
                        }
                        if (f.rtt_direct_depth_fog && f.rtt_depth_zbp == pass_zbp) break; // live fused Z reader!
                        if (f.is_clear) {
                            if (f.clear_has_z && f.zbp == pass_zbp) { depth_dead_after_pass = true; break; }
                            continue;
                        }
                        if (f.zbp == pass_zbp && (f.ztst != 1u || f.zwrite)) break; // live reader/modifier
                    }
                    // Also if depth_load_is_clear && !pass_writes_depth, Z remains identically eff_clear_z ->
                    // use Memoryless Depth + DontCare and keep de.pending_clear = true!
                    const bool readonly_clear = depth_load_is_clear && !pass_writes_depth;
                    const bool can_memless = (depth_dead_after_pass || readonly_clear) && depth_load_is_clear;
                    id<MTLTexture> memless_z = can_memless
                        ? impl_->ensure_depth_memless_tex(rt.scaled_w, rt.scaled_h) : nil;
                    rp.depthAttachment.texture = memless_z ? memless_z : de.depth_tex;
                    rp.depthAttachment.storeAction = (depth_dead_after_pass || readonly_clear)
                        ? MTLStoreActionDontCare : MTLStoreActionStore;
                    if (readonly_clear) {
                        de.pending_clear = true;
                        de.pending_clear_z = eff_clear_z;
                        de.initialized = false;
                    } else if (depth_dead_after_pass) {
                        de.initialized = false;
                    }
                }
            }

            id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rp];
            [enc setCullMode:MTLCullModeNone];
            [enc setVertexBuffer:slot.vbuf offset:0 atIndex:0];
            [enc setVertexBuffer:slot.ubuf offset:0 atIndex:1];
            [enc setFragmentBuffer:slot.ubuf offset:0 atIndex:1];
            [enc setFragmentSamplerState:impl_->samp_near atIndex:2];

            id<MTLRenderPipelineState> cur_pso = nil;
            id<MTLDepthStencilState>   cur_dss = nil;
            id<MTLTexture>             cur_tex = nil;
            id<MTLTexture>             cur_clut = nil;
            uint8_t  cur_wu = 0xFF, cur_wv = 0xFF;
            uint32_t cur_vp_w = 0, cur_vp_h = 0;
            uint32_t cur_sx0 = 0xFFFFFFFFu, cur_sy0 = 0, cur_sx1 = 0, cur_sy1 = 0;

            // Coalesce all draws in [di..pass_end) into ONE TBDR render pass
            // AND mega-batch consecutive identical-pipeline/texture draws into ONE drawPrimitives call!
            const uint32_t pass_rt_scale = rt.rt_scale;
            while (di < pass_end) {
                const RecordedDraw& d = impl_->frame_draws[di];
                if (d.is_z_clear_only || d.skip_fused) { ++di; continue; }

                // Viewport maps [0..rt_native] -> [0..vp_w, 0..vp_h] inside rt.color_tex
                const uint32_t vp_w = std::min<uint32_t>(d.rt_native_w * pass_rt_scale, rt.scaled_w);
                const uint32_t vp_h = std::min<uint32_t>(d.rt_native_h * pass_rt_scale, rt.scaled_h);
                const float sx_scale = static_cast<float>(vp_w) / static_cast<float>(std::max(d.rt_native_w, 1u));
                const float sy_scale = static_cast<float>(vp_h) / static_cast<float>(std::max(d.rt_native_h, 1u));
                const uint32_t raw_sx0 = static_cast<uint32_t>(std::floor(d.sc_x0 * sx_scale));
                const uint32_t raw_sy0 = static_cast<uint32_t>(std::floor(d.sc_y0 * sy_scale));
                if (raw_sx0 >= rt.scaled_w || raw_sy0 >= rt.scaled_h) { ++di; continue; }
                const uint32_t sx0 = raw_sx0;
                const uint32_t sy0 = raw_sy0;
                const uint32_t sx1 = std::min<uint32_t>(static_cast<uint32_t>(std::ceil((d.sc_x1 + 1u) * sx_scale)), rt.scaled_w);
                const uint32_t sy1 = std::min<uint32_t>(static_cast<uint32_t>(std::ceil((d.sc_y1 + 1u) * sy_scale)), rt.scaled_h);
                if (sx1 <= sx0 || sy1 <= sy0) { ++di; continue; }

                if (vp_w != cur_vp_w || vp_h != cur_vp_h) {
                    [enc setViewport:MTLViewport{0.0, 0.0, static_cast<double>(vp_w), static_cast<double>(vp_h), 0.0, 1.0}];
                    cur_vp_w = vp_w;
                    cur_vp_h = vp_h;
                }
                if (sx0 != cur_sx0 || sy0 != cur_sy0 || sx1 != cur_sx1 || sy1 != cur_sy1) {
                    [enc setScissorRect:MTLScissorRect{sx0, sy0, sx1 - sx0, sy1 - sy0}];
                    cur_sx0 = sx0; cur_sy0 = sy0; cur_sx1 = sx1; cur_sy1 = sy1;
                }

                const bool d_alpha_dead = pass_alpha_dead_before_fog && (di < intile_fog_first_idx);
                id<MTLRenderPipelineState> want_pso = pass_intile_depth_fog
                    ? impl_->get_scene_mrt_pso(d.pso_kind, d.wm_idx, d.zwrite, d_alpha_dead, d.fast_3d_mod)
                    : impl_->get_scene_pso(d.pso_kind, d.wm_idx, pass_uses_depth);
                if (!want_pso) { ++di; continue; }
                if (want_pso != cur_pso) {
                    [enc setRenderPipelineState:want_pso];
                    cur_pso = want_pso;
                }
                if (pass_uses_depth) {
                    id<MTLDepthStencilState> want_dss = impl_->dss[d.ztst][d.zwrite ? 1 : 0];
                    if (want_dss != cur_dss) {
                        [enc setDepthStencilState:want_dss];
                        cur_dss = want_dss;
                    }
                }
                auto resolve_bind_tex = [&](const RecordedDraw& rec) -> id<MTLTexture> {
                    if (rec.rtt_direct_depth_fog) {
                        if (pass_intile_depth_fog) return impl_->white_tex;
                        DepthEntry& de = impl_->get_or_create_depth(rec.rtt_depth_zbp, rt.fbw, rt.scaled_w, rt.scaled_h);
                        if (de.depth_tex) return de.depth_tex;
                    }
                    if (rec.self_feedback && fb_copy) return fb_copy;
                    if (rec.rtt_src_fbp >= 0) {
                        const uint32_t sfbp = static_cast<uint32_t>(rec.rtt_src_fbp);
                        RtEntry* rtp = (sfbp < GS_NUM_PAGES) ? impl_->rt_by_fbp[sfbp] : nullptr;
                        if (rtp) {
                            if (rec.rtt_use_alpha_idx_r8 && rtp->alpha_idx_tex) {
                                return rtp->alpha_idx_tex;
                            }
                            if (rtp->color_tex) return rtp->color_tex;
                        }
                    }
                    return rec.tex ? rec.tex : impl_->white_tex;
                };
                id<MTLTexture> bind_tex = resolve_bind_tex(d);
                if (bind_tex != cur_tex) {
                    [enc setFragmentTexture:bind_tex atIndex:0];
                    cur_tex = bind_tex;
                }
                id<MTLTexture> bind_clut = d.clut_tex ? d.clut_tex : impl_->white_tex;
                if (bind_clut != cur_clut) {
                    [enc setFragmentTexture:bind_clut atIndex:1];
                    cur_clut = bind_clut;
                }
                if (d.wm_u_clamp != cur_wu || d.wm_v_clamp != cur_wv) {
                    [enc setFragmentSamplerState:impl_->samp_aniso[d.wm_u_clamp][d.wm_v_clamp] atIndex:0];
                    [enc setFragmentSamplerState:impl_->samp_lin[d.wm_u_clamp][d.wm_v_clamp] atIndex:1];
                    cur_wu = d.wm_u_clamp;
                    cur_wv = d.wm_v_clamp;
                }

                // Mega-batch contiguous vertices sharing exact GPU pipeline/writeMask/texture/scissor state!
                const uint32_t batch_first = d.first_vertex;
                uint32_t batch_count = d.vertex_count;
                const bool can_batch = !d.self_feedback || d.self_fb_preserves_alpha;
                ++di;
                if (can_batch) {
                    while (di < pass_end) {
                        const RecordedDraw& nxt = impl_->frame_draws[di];
                        if (nxt.is_z_clear_only || nxt.skip_fused) break;
                        if (nxt.self_feedback != d.self_feedback ||
                            nxt.self_fb_preserves_alpha != d.self_fb_preserves_alpha) break;
                        if (nxt.prim_kind != d.prim_kind || nxt.pso_kind != d.pso_kind ||
                            nxt.wm_idx != d.wm_idx ||
                            nxt.ztst != d.ztst || nxt.zwrite != d.zwrite ||
                            nxt.fast_3d_mod != d.fast_3d_mod ||
                            (pass_alpha_dead_before_fog && ((di < intile_fog_first_idx) != d_alpha_dead)) ||
                            nxt.wm_u_clamp != d.wm_u_clamp || nxt.wm_v_clamp != d.wm_v_clamp) break;
                        if (nxt.rt_native_w != d.rt_native_w || nxt.rt_native_h != d.rt_native_h ||
                            nxt.sc_x0 != d.sc_x0 || nxt.sc_y0 != d.sc_y0 ||
                            nxt.sc_x1 != d.sc_x1 || nxt.sc_y1 != d.sc_y1) break;
                        if (nxt.first_vertex != batch_first + batch_count) break;
                        if (resolve_bind_tex(nxt) != bind_tex) break;
                        if ((nxt.clut_tex ? nxt.clut_tex : impl_->white_tex) != bind_clut) break;
                        batch_count += nxt.vertex_count;
                        ++di;
                    }
                }

                MTLPrimitiveType mpt = MTLPrimitiveTypeTriangle;
                if (d.prim_kind == 1) mpt = MTLPrimitiveTypeLine;
                else if (d.prim_kind == 0) mpt = MTLPrimitiveTypePoint;
                [enc drawPrimitives:mpt vertexStart:batch_first vertexCount:batch_count];
            }
            [enc endEncoding];
        }

        Impl* raw_impl = impl_.get();

        // Clear frame staging lists and rotate 512-page dirty bitmask for next frame
        impl_->frame_draws.clear();
        impl_->active_vert_count = 0;
        impl_->active_vptr = nullptr;
        impl_->frame_uniforms.clear();
        impl_->frame_uploads.clear();
        impl_->frame_staging.clear();
        impl_->rotate_dirty_page_mask(gs);

        // ====================================================================
        // Choose Presentation Source: 4K Hardware RT vs Direct VRAM (Boot/FMV)
        // ====================================================================
        id<MTLTexture> src_tex = nil;
        uint32_t src_w = disp.width ? disp.width : 640u;
        uint32_t src_h = disp.height ? disp.height : 448u;
        float uv_sx = 1.0f, uv_sy = 1.0f, uv_ox = 0.0f, uv_oy = 0.0f;

        const bool en1 = (disp.pmode & 1u) != 0u;
        const bool en2 = (disp.pmode & 2u) != 0u;
        if (disp.fbp < GS_NUM_PAGES) impl_->known_disp_fbp[disp.fbp] = true;
        if (en1) {
            const uint32_t f1 = static_cast<uint32_t>(disp.dispfb1 & 0x1FFu);
            if (f1 < GS_NUM_PAGES) impl_->known_disp_fbp[f1] = true;
        }
        if (en2) {
            const uint32_t f2 = static_cast<uint32_t>(disp.dispfb2 & 0x1FFu);
            if (f2 < GS_NUM_PAGES) impl_->known_disp_fbp[f2] = true;
        }
        bool use_c1 = false;
        if (en1 && en2) {
            use_c1 = (disp.display1 != 0u) || ((disp.dispfb1 & 0x1FFu) == (disp.dispfb2 & 0x1FFu));
        } else if (en1) {
            use_c1 = true;
        } else if (en2) {
            use_c1 = false;
        } else {
            use_c1 = (disp.display1 != 0u || disp.dispfb1 != 0u) || (disp.display2 == 0u && disp.dispfb2 == 0u);
        }
        const uint64_t active_dispfb = use_c1 ? disp.dispfb1 : disp.dispfb2;
        const uint32_t dbx = static_cast<uint32_t>((active_dispfb >> 32) & 0x7FFu);
        const uint32_t dby = static_cast<uint32_t>((active_dispfb >> 43) & 0x7FFu);

        auto rit = impl_->rt_pool.find(disp.fbp);
        if (rit != impl_->rt_pool.end() && rit->second.color_tex &&
            rit->second.last_gpu_write_seq > rit->second.last_vram_write_seq) {
            src_tex = rit->second.color_tex;
            src_w = rit->second.scaled_w;
            src_h = rit->second.scaled_h;
            const float eff_sx = rit->second.eff_sx;
            const float eff_sy = rit->second.eff_sy;
            const float active_w = std::min<float>(static_cast<float>(disp.width ? disp.width : rit->second.native_w) * eff_sx,
                                                   static_cast<float>(src_w));
            const float active_h = std::min<float>(static_cast<float>(disp.height ? disp.height : rit->second.native_h) * eff_sy,
                                                   static_cast<float>(src_h));
            uv_sx = active_w / static_cast<float>(src_w);
            uv_sy = active_h / static_cast<float>(src_h);
            uv_ox = std::min<float>(static_cast<float>(dbx) * eff_sx / static_cast<float>(src_w), 1.0f - uv_sx);
            uv_oy = std::min<float>(static_cast<float>(dby) * eff_sy / static_cast<float>(src_h), 1.0f - uv_sy);
        } else {
            // Direct VRAM framebuffer decode (boot logos, legal screens, IPU FMVs) - triple-buffered!
            impl_->ensure_slot_vram_disp_tex(slot, src_w, src_h);
            if (slot.vram_disp_tex && impl_->vram_disp_buf.resize_uninit(static_cast<size_t>(src_w) * src_h)) {
                gs.decode_framebuffer_rgba8(disp.fbp, disp.fbw ? disp.fbw : (src_w + 63u) / 64u,
                                            disp.psm, src_w, src_h, impl_->vram_disp_buf.data());
                [slot.vram_disp_tex replaceRegion:MTLRegionMake2D(0, 0, src_w, src_h)
                                      mipmapLevel:0
                                        withBytes:impl_->vram_disp_buf.data()
                                      bytesPerRow:static_cast<NSUInteger>(src_w) * 4u];
                src_tex = slot.vram_disp_tex;
            }
        }
        // Optional Apple MetalFX Spatial Upscaling (encoded directly into scene_cb BEFORE nextDrawable!)
        bool used_metalfx = false;
        if (src_tex && impl_->metalfx_enabled.load(std::memory_order_acquire) &&
            uv_ox == 0.0f && uv_oy == 0.0f) {
            const uint32_t target_w = impl_->last_drawable_w ? impl_->last_drawable_w
                                                             : (impl_->cfg.output_width ? impl_->cfg.output_width : src_w);
            const uint32_t target_h = impl_->last_drawable_h ? impl_->last_drawable_h
                                                             : (impl_->cfg.output_height ? impl_->cfg.output_height : src_h);
            double tvx = 0, tvy = 0, tvw = target_w, tvh = target_h;
            impl_->compute_aspect_viewport(target_w, target_h, tvx, tvy, tvw, tvh);
            const uint32_t active_sw = std::max<uint32_t>(1u, static_cast<uint32_t>(std::round(static_cast<float>(src_w) * uv_sx)));
            const uint32_t active_sh = std::max<uint32_t>(1u, static_cast<uint32_t>(std::round(static_cast<float>(src_h) * uv_sy)));
            const uint32_t fx_out_w  = std::max<uint32_t>(1u, static_cast<uint32_t>(std::round(tvw)));
            const uint32_t fx_out_h  = std::max<uint32_t>(1u, static_cast<uint32_t>(std::round(tvh)));
            id<MTLTexture> fx_tex = impl_->encode_metalfx_upscale(cb, src_tex, active_sw, active_sh, fx_out_w, fx_out_h);
            if (fx_tex) {
                src_tex = fx_tex;
                src_w = fx_out_w;
                src_h = fx_out_h;
                uv_sx = 1.0f;
                uv_sy = 1.0f;
                uv_ox = 0.0f;
                uv_oy = 0.0f;
                used_metalfx = true;
            }
        }
        impl_->last_presented_src = src_tex;

        // ====================================================================
        // Decoupled Windowed Presentation (scene_cb commits BEFORE nextDrawable!)
        //   - Windowed: commits scene_cb immediately so GPU executes 4K 3D + MetalFX
        //     in parallel while [layer nextDrawable] waits on compositor, then encodes
        //     tiny present + overlay pass into present_cb!
        //   - Headless: single unified command buffer with zero overhead.
        // ====================================================================
        const auto t_pres0 = std::chrono::steady_clock::now();
        dispatch_semaphore_t sem = impl_->in_flight_sem;
        const bool is_windowed = (impl_->layer != nil && !impl_->cfg.headless);

        auto encode_present_pass = [&](id<MTLCommandBuffer> target_cb, id<MTLTexture> dst_tex, bool is_bgra) {
            const uint32_t dst_w = static_cast<uint32_t>(dst_tex.width);
            const uint32_t dst_h = static_cast<uint32_t>(dst_tex.height);

            MTLRenderPassDescriptor* prp = [MTLRenderPassDescriptor renderPassDescriptor];
            prp.colorAttachments[0].texture = dst_tex;
            prp.colorAttachments[0].loadAction = MTLLoadActionClear;
            const double bg_r = static_cast<double>(disp.bgcolor & 0xFFu) / 255.0;
            const double bg_g = static_cast<double>((disp.bgcolor >> 8) & 0xFFu) / 255.0;
            const double bg_b = static_cast<double>((disp.bgcolor >> 16) & 0xFFu) / 255.0;
            prp.colorAttachments[0].clearColor = MTLClearColorMake(bg_r, bg_g, bg_b, 1.0);
            prp.colorAttachments[0].storeAction = MTLStoreActionStore;

            id<MTLRenderCommandEncoder> penc = [target_cb renderCommandEncoderWithDescriptor:prp];
            double vx = 0, vy = 0, vw = dst_w, vh = dst_h;
            impl_->compute_aspect_viewport(dst_w, dst_h, vx, vy, vw, vh);
            [penc setViewport:MTLViewport{vx, vy, vw, vh, 0.0, 1.0}];
            [penc setRenderPipelineState:(is_bgra ? impl_->pso_present_bgra : impl_->pso_present_rgba)];

            PresentUniform pu{};
            pu.src_w = static_cast<float>(src_w);
            pu.src_h = static_cast<float>(src_h);
            pu.inv_src_w = 1.0f / pu.src_w;
            pu.inv_src_h = 1.0f / pu.src_h;
            pu.vp_sx = uv_sx;
            pu.vp_sy = uv_sy;
            pu.vp_ox = uv_ox;
            pu.vp_oy = uv_oy;
            const uint32_t active_sw = std::max<uint32_t>(1u, static_cast<uint32_t>(std::round(pu.src_w * uv_sx)));
            const uint32_t active_sh = std::max<uint32_t>(1u, static_cast<uint32_t>(std::round(pu.src_h * uv_sy)));
            const uint32_t vp_w = std::max<uint32_t>(1u, static_cast<uint32_t>(std::round(vw)));
            const uint32_t vp_h = std::max<uint32_t>(1u, static_cast<uint32_t>(std::round(vh)));
            pu.use_bicubic = (!used_metalfx &&
                              (impl_->cfg.sharpen || vp_w * 2u > active_sw * 3u || vp_h * 2u > active_sh * 3u)) ? 1u : 0u;
            [penc setFragmentBytes:&pu length:sizeof(pu) atIndex:0];
            [penc setFragmentTexture:src_tex atIndex:0];
            [penc setFragmentSamplerState:impl_->samp_present atIndex:0];
            [penc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];

            id<MTLTexture> ov = nil;
            {
                std::lock_guard<std::mutex> lk(impl_->overlay_mtx);
                ov = impl_->overlay_tex;
            }
            if (ov) {
                [penc setViewport:MTLViewport{0.0, 0.0, static_cast<double>(dst_w), static_cast<double>(dst_h), 0.0, 1.0}];
                [penc setRenderPipelineState:(is_bgra ? impl_->pso_overlay_bgra : impl_->pso_overlay_rgba)];
                [penc setFragmentTexture:ov atIndex:0];
                [penc setFragmentSamplerState:impl_->samp_present atIndex:0];
                [penc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            }
            [penc endEncoding];
        };

        if (is_windowed) {
            // 1. Commit scene_cb FIRST so Apple Silicon GPU starts rendering 3D passes immediately!
            [cb addCompletedHandler:^(id<MTLCommandBuffer> finished) {
                if (finished.status != MTLCommandBufferStatusCompleted) {
                    log_msg(LogLevel::Error, "metal", "Scene command buffer failed: %s",
                            finished.error ? finished.error.localizedDescription.UTF8String : "unknown");
                }
                if (finished.GPUEndTime > finished.GPUStartTime) {
                    std::lock_guard<std::mutex> lk(raw_impl->stats_mtx);
                    const double start_t = std::max(finished.GPUStartTime, raw_impl->last_gpu_end_time);
                    const double ms = std::max(0.0, finished.GPUEndTime - start_t) * 1000.0;
                    if (finished.GPUEndTime > raw_impl->last_gpu_end_time) {
                        raw_impl->last_gpu_end_time = finished.GPUEndTime;
                    }
                    raw_impl->stats.pass_scene_ms = ms;
                }
            }];
            [cb commit];

            // 2. Acquire drawable & commit tiny present_cb (or empty FIFO fence_cb if drawable timed out)
            id<CAMetalDrawable> drawable = [impl_->layer nextDrawable];
            id<MTLCommandBuffer> pcb = [impl_->queue commandBuffer];
            if (!pcb) {
                log_msg(LogLevel::Error, "metal", "Present commandBuffer allocation returned nil; draining scene buffer");
                [cb waitUntilCompleted];
                dispatch_semaphore_signal(sem);
            } else {
                if (drawable && drawable.texture && src_tex) {
                    impl_->last_drawable_w = static_cast<uint32_t>(drawable.texture.width);
                    impl_->last_drawable_h = static_cast<uint32_t>(drawable.texture.height);
                    encode_present_pass(pcb, drawable.texture, true);
                    [pcb presentDrawable:drawable];
                }
                [pcb addCompletedHandler:^(id<MTLCommandBuffer> finished) {
                    if (finished.status != MTLCommandBufferStatusCompleted) {
                        log_msg(LogLevel::Error, "metal", "Present command buffer failed: %s",
                                finished.error ? finished.error.localizedDescription.UTF8String : "unknown");
                    }
                    if (finished.GPUEndTime > finished.GPUStartTime) {
                        std::lock_guard<std::mutex> lk(raw_impl->stats_mtx);
                        const double start_t = std::max(finished.GPUStartTime, raw_impl->last_gpu_end_time);
                        const double ms = std::max(0.0, finished.GPUEndTime - start_t) * 1000.0;
                        if (finished.GPUEndTime > raw_impl->last_gpu_end_time) {
                            raw_impl->last_gpu_end_time = finished.GPUEndTime;
                        }
                        raw_impl->stats.pass_present_ms = ms;
                        raw_impl->stats.last_gpu_ms = raw_impl->stats.pass_scene_ms + ms;
                    }
                    dispatch_semaphore_signal(sem);
                }];
                [pcb commit];
                impl_->last_pcb = pcb;
            }
        } else {
            impl_->ensure_offscreen(impl_->cfg.output_width ? impl_->cfg.output_width : src_w,
                                    impl_->cfg.output_height ? impl_->cfg.output_height : src_h);
            id<MTLTexture> dst_tex = impl_->offscreen_tex;
            if (dst_tex && src_tex) {
                encode_present_pass(cb, dst_tex, false);
            }
            [cb addCompletedHandler:^(id<MTLCommandBuffer> finished) {
                if (finished.status != MTLCommandBufferStatusCompleted) {
                    log_msg(LogLevel::Error, "metal", "Frame command buffer failed: %s",
                            finished.error ? finished.error.localizedDescription.UTF8String : "unknown");
                }
                if (finished.GPUEndTime > finished.GPUStartTime) {
                    std::lock_guard<std::mutex> lk(raw_impl->stats_mtx);
                    const double start_t = std::max(finished.GPUStartTime, raw_impl->last_gpu_end_time);
                    const double ms = std::max(0.0, finished.GPUEndTime - start_t) * 1000.0;
                    if (finished.GPUEndTime > raw_impl->last_gpu_end_time) {
                        raw_impl->last_gpu_end_time = finished.GPUEndTime;
                    }
                    raw_impl->stats.pass_scene_ms = ms;
                    raw_impl->stats.pass_present_ms = 0.0;
                    raw_impl->stats.last_gpu_ms = ms;
                }
                dispatch_semaphore_signal(sem);
            }];
            [cb commit];
            impl_->last_pcb = cb;
        }

        const auto t_end = std::chrono::steady_clock::now();
        const double enc_ms = std::chrono::duration<double, std::milli>(t_pres0 - t_enc0).count();
        const double pres_ms = std::chrono::duration<double, std::milli>(t_end - t_pres0).count();
        const double elapsed_s = std::chrono::duration<double>(t_end - impl_->fps_t0).count();

        std::lock_guard<std::mutex> lk(impl_->stats_mtx);
        ++impl_->stats.frames_presented;
        impl_->stats.draw_calls       += impl_->frame_stat_draws;
        impl_->stats.vertices         += impl_->frame_stat_verts;
        impl_->stats.tex_cache_hits   += impl_->frame_stat_tex_hits;
        impl_->stats.tex_cache_misses += impl_->frame_stat_tex_misses;
        impl_->stats.tex_uploads      += impl_->frame_stat_tex_uploads;
        impl_->frame_stat_draws = impl_->frame_stat_verts = 0;
        impl_->frame_stat_tex_hits = impl_->frame_stat_tex_misses = impl_->frame_stat_tex_uploads = 0;
        impl_->stats.last_encode_ms = enc_ms;
        impl_->stats.last_present_ms = pres_ms;
        ++impl_->fps_frames;
        if (elapsed_s >= 0.25) {
            impl_->stats.avg_fps = static_cast<double>(impl_->fps_frames) / elapsed_s;
            impl_->fps_frames = 0;
            impl_->fps_t0 = t_end;
        }
    }
}

bool MetalRenderer::readback_rgba(std::vector<uint32_t>& out_rgba, uint32_t& out_w, uint32_t& out_h) {
    if (!impl_ || !impl_->initialized) return false;
    @autoreleasepool {
        if (impl_->last_pcb) {
            [impl_->last_pcb waitUntilCompleted];
        }
        id<MTLTexture> src = impl_->offscreen_tex ? impl_->offscreen_tex : impl_->last_presented_src;
        if (!src) return false;

        out_w = static_cast<uint32_t>(src.width);
        out_h = static_cast<uint32_t>(src.height);
        out_rgba.resize(static_cast<size_t>(out_w) * out_h);

        if (src.storageMode == MTLStorageModeShared) {
            [src getBytes:out_rgba.data()
              bytesPerRow:static_cast<NSUInteger>(out_w) * 4u
               fromRegion:MTLRegionMake2D(0, 0, out_w, out_h)
              mipmapLevel:0];
            return true;
        }

        // Private texture: blit to a temporary shared buffer
        const size_t bytes = static_cast<size_t>(out_w) * out_h * 4u;
        id<MTLBuffer> tmp = [impl_->device newBufferWithLength:bytes options:MTLResourceStorageModeShared];
        if (!tmp) return false;
        id<MTLCommandBuffer> cb = [impl_->queue commandBuffer];
        id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
        [blit copyFromTexture:src
                  sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
                   sourceSize:MTLSizeMake(out_w, out_h, 1)
                     toBuffer:tmp
            destinationOffset:0
       destinationBytesPerRow:static_cast<NSUInteger>(out_w) * 4u
     destinationBytesPerImage:bytes];
        [blit endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        std::memcpy(out_rgba.data(), tmp.contents, bytes);
        return true;
    }
}

bool MetalRenderer::capture_png(const std::string& path) {
    std::vector<uint32_t> rgba;
    uint32_t w = 0, h = 0;
    if (!readback_rgba(rgba, w, h) || w == 0 || h == 0) return false;

    @autoreleasepool {
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        CGDataProviderRef provider = CGDataProviderCreateWithData(
            nullptr, rgba.data(), rgba.size() * 4u, nullptr);
        const CGBitmapInfo bmp_info = static_cast<CGBitmapInfo>(kCGBitmapByteOrder32Big) |
                                      static_cast<CGBitmapInfo>(kCGImageAlphaNoneSkipLast);
        CGImageRef img = CGImageCreate(
            w, h, 8, 32, static_cast<size_t>(w) * 4u, cs,
            bmp_info,
            provider, nullptr, false, kCGRenderingIntentDefault);
        CGDataProviderRelease(provider);
        CGColorSpaceRelease(cs);
        if (!img) return false;

        NSURL* url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:path.c_str()]];
        CGImageDestinationRef dest = CGImageDestinationCreateWithURL(
            (__bridge CFURLRef)url, CFSTR("public.png"), 1, nullptr);
        bool ok = false;
        if (dest) {
            CGImageDestinationAddImage(dest, img, nullptr);
            ok = CGImageDestinationFinalize(dest);
            CFRelease(dest);
        }
        CGImageRelease(img);
        return ok;
    }
}

RendererStats MetalRenderer::stats() const {
    std::lock_guard<std::mutex> lk(impl_->stats_mtx);
    return impl_->stats;
}

} // namespace cod3
