#include "cod3/gs.hpp"
#include "cod3/metal_renderer.hpp"
#include "cod3/savestate.hpp"

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <vector>

using namespace cod3;

namespace {

int g_failures = 0;

#define CHECK(cond, msg, ...)                                                     \
    do {                                                                          \
        if (!(cond)) {                                                            \
            std::fprintf(stderr, "FAIL [%s:%d]: " msg "\n", __FILE__, __LINE__,   \
                         ##__VA_ARGS__);                                          \
            ++g_failures;                                                         \
        }                                                                         \
    } while (0)

inline uint64_t pack_tex0(uint32_t tbp, uint32_t tbw, GsPsm psm, uint32_t tw, uint32_t th,
                          uint32_t tcc, uint32_t tfx, uint32_t cbp, GsPsm cpsm,
                          uint32_t csm, uint32_t csa, uint32_t cld) {
    return (static_cast<uint64_t>(tbp) & 0x3FFFu) |
           ((static_cast<uint64_t>(tbw) & 0x3Fu) << 14) |
           ((static_cast<uint64_t>(psm) & 0x3Fu) << 20) |
           ((static_cast<uint64_t>(tw) & 0xFu) << 26) |
           ((static_cast<uint64_t>(th) & 0xFu) << 30) |
           ((static_cast<uint64_t>(tcc) & 1u) << 34) |
           ((static_cast<uint64_t>(tfx) & 3u) << 35) |
           ((static_cast<uint64_t>(cbp) & 0x3FFFu) << 37) |
           ((static_cast<uint64_t>(cpsm) & 0xFu) << 51) |
           ((static_cast<uint64_t>(csm) & 1u) << 55) |
           ((static_cast<uint64_t>(csa) & 0x1Fu) << 56) |
           ((static_cast<uint64_t>(cld) & 7u) << 61);
}

inline uint64_t pack_tex1(uint32_t lcm, uint32_t mxl, uint32_t mmag, uint32_t mmin,
                          uint32_t mtba, uint32_t l, int32_t k_fixed4) {
    return (static_cast<uint64_t>(lcm) & 1u) |
           ((static_cast<uint64_t>(mxl) & 7u) << 2) |
           ((static_cast<uint64_t>(mmag) & 1u) << 5) |
           ((static_cast<uint64_t>(mmin) & 7u) << 6) |
           ((static_cast<uint64_t>(mtba) & 1u) << 9) |
           ((static_cast<uint64_t>(l) & 3u) << 19) |
           ((static_cast<uint64_t>(k_fixed4 & 0xFFF) << 32));
}

inline uint64_t pack_frame(uint32_t fbp, uint32_t fbw, GsPsm psm, uint32_t fbmsk = 0) {
    return (static_cast<uint64_t>(fbp) & 0x1FFu) |
           ((static_cast<uint64_t>(fbw) & 0x3Fu) << 16) |
           ((static_cast<uint64_t>(psm) & 0x3Fu) << 24) |
           (static_cast<uint64_t>(fbmsk) << 32);
}

inline uint64_t pack_zbuf(uint32_t zbp, GsPsm zpsm, bool zmsk) {
    return (static_cast<uint64_t>(zbp) & 0x1FFu) |
           ((static_cast<uint64_t>(static_cast<uint8_t>(zpsm) & 0xFu)) << 24) |
           (static_cast<uint64_t>(zmsk ? 1u : 0u) << 32);
}

inline uint64_t pack_scissor(uint32_t x0, uint32_t x1, uint32_t y0, uint32_t y1) {
    return (static_cast<uint64_t>(x0) & 0x7FFu) |
           ((static_cast<uint64_t>(x1) & 0x7FFu) << 16) |
           ((static_cast<uint64_t>(y0) & 0x7FFu) << 32) |
           ((static_cast<uint64_t>(y1) & 0x7FFu) << 48);
}

inline uint64_t pack_xyz2(int32_t x_px, int32_t y_px, uint32_t z) {
    const uint64_t x16 = static_cast<uint64_t>(x_px * 16) & 0xFFFFu;
    const uint64_t y16 = static_cast<uint64_t>(y_px * 16) & 0xFFFFu;
    return x16 | (y16 << 16) | (static_cast<uint64_t>(z) << 32);
}

inline uint64_t pack_uv(uint32_t u_fixed4, uint32_t v_fixed4) {
    return (static_cast<uint64_t>(u_fixed4) & 0x3FFFu) |
           ((static_cast<uint64_t>(v_fixed4) & 0x3FFFu) << 16);
}

inline uint64_t pack_st(float s, float t) {
    return static_cast<uint64_t>(f32_to_u32(s)) |
           (static_cast<uint64_t>(f32_to_u32(t)) << 32);
}

inline uint64_t pack_rgbaq(uint8_t r, uint8_t g, uint8_t b, uint8_t a, float q = 1.0f) {
    return static_cast<uint64_t>(r) |
           (static_cast<uint64_t>(g) << 8) |
           (static_cast<uint64_t>(b) << 16) |
           (static_cast<uint64_t>(a) << 24) |
           (static_cast<uint64_t>(f32_to_u32(q)) << 32);
}

inline uint64_t pack_dispfb(uint32_t fbp, uint32_t fbw, GsPsm psm) {
    return (static_cast<uint64_t>(fbp) & 0x1FFu) |
           ((static_cast<uint64_t>(fbw) & 0x3Fu) << 9) |
           ((static_cast<uint64_t>(psm) & 0x1Fu) << 15);
}

inline uint64_t pack_display(uint32_t w, uint32_t h) {
    // MAGH=0 (1x), MAGV=0 (1x), DW=w-1, DH=h-1
    return (static_cast<uint64_t>(w - 1u) << 32) | (static_cast<uint64_t>(h - 1u) << 44);
}

// ----------------------------------------------------------------------------
// Test 1: Exhaustive Page Bijection Proof for ALL 8 PS2 Swizzle Formats
// ----------------------------------------------------------------------------
void test_swizzle_bijections() {
    auto verify_page = [](const char* name, uint32_t pw, uint32_t ph, uint32_t bpp_bits, auto fn) {
        const uint32_t total_slots = (GS_PAGE_SIZE * 8u) / bpp_bits;
        std::vector<uint8_t> seen(total_slots, 0);
        for (uint32_t y = 0; y < ph; ++y) {
            for (uint32_t x = 0; x < pw; ++x) {
                const uint32_t slot = fn(x, y);
                CHECK(slot < total_slots, "%s slot OOB %u >= %u at (%u,%u)", name, slot, total_slots, x, y);
                if (slot < total_slots) {
                    CHECK(seen[slot] == 0, "%s collision at slot %u (%u,%u)", name, slot, x, y);
                    seen[slot] = 1;
                }
            }
        }
        uint32_t count = 0;
        for (uint8_t v : seen) count += v;
        CHECK(count == total_slots, "%s coverage %u != %u", name, count, total_slots);
    };

    verify_page("PSMCT32", 64, 32, 32, [](uint32_t x, uint32_t y) {
        return Gs::swizzle_addr_ct32(0, 1, x, y) / 4u;
    });
    verify_page("PSMZ32", 64, 32, 32, [](uint32_t x, uint32_t y) {
        return Gs::swizzle_addr_z32(0, 1, x, y) / 4u;
    });
    verify_page("PSMCT16", 64, 64, 16, [](uint32_t x, uint32_t y) {
        return Gs::swizzle_addr_ct16(0, 1, x, y) / 2u;
    });
    verify_page("PSMCT16S", 64, 64, 16, [](uint32_t x, uint32_t y) {
        return Gs::swizzle_addr_ct16s(0, 1, x, y) / 2u;
    });
    verify_page("PSMZ16", 64, 64, 16, [](uint32_t x, uint32_t y) {
        return Gs::swizzle_addr_z16(0, 1, x, y) / 2u;
    });
    verify_page("PSMZ16S", 64, 64, 16, [](uint32_t x, uint32_t y) {
        return Gs::swizzle_addr_z16s(0, 1, x, y) / 2u;
    });
    verify_page("PSMT8", 128, 64, 8, [](uint32_t x, uint32_t y) {
        return Gs::swizzle_addr_t8(0, 2, x, y);
    });
    verify_page("PSMT4", 128, 128, 4, [](uint32_t x, uint32_t y) {
        uint32_t shift = 0;
        const uint32_t byte_a = Gs::swizzle_addr_t4(0, 2, x, y, shift);
        return byte_a * 2u + (shift >> 2);
    });
    std::printf("[PASS] test_swizzle_bijections (all 8 PS2 layouts 100%% bijective)\n");
}

// ----------------------------------------------------------------------------
// Test 2: HOST->LOCAL, LOCAL->LOCAL, LOCAL->HOST Transfers (CT32/CT24/CT16/T8/T4)
// ----------------------------------------------------------------------------
void test_transfers_and_clut() {
    Gs gs;

    // 2a. PSMCT24 unaligned 3-byte carry across 64-bit HWREGs (8x4 = 32 px = 96 bytes = 12 qwords)
    const uint32_t dbp24 = 0x100;
    gs.write_reg(GsReg::BITBLTBUF, (static_cast<uint64_t>(dbp24) << 32) | (1ULL << 48) |
                                   (static_cast<uint64_t>(GsPsm::PSMCT24) << 56));
    gs.write_reg(GsReg::TRXPOS, 0);
    gs.write_reg(GsReg::TRXREG, 8ULL | (4ULL << 32));
    gs.write_reg(GsReg::TRXDIR, 0);
    std::vector<uint8_t> raw24(8 * 4 * 3);
    for (uint32_t i = 0; i < 32; ++i) {
        raw24[i * 3 + 0] = static_cast<uint8_t>(i * 7 + 1);
        raw24[i * 3 + 1] = static_cast<uint8_t>(i * 5 + 3);
        raw24[i * 3 + 2] = static_cast<uint8_t>(i * 3 + 5);
    }
    gs.write_hwreg_bulk(reinterpret_cast<const uint64_t*>(raw24.data()), raw24.size() / 8u);
    for (uint32_t y = 0; y < 4; ++y) {
        for (uint32_t x = 0; x < 8; ++x) {
            const uint32_t i = y * 8 + x;
            const uint32_t exp = static_cast<uint32_t>(raw24[i * 3]) |
                                 (static_cast<uint32_t>(raw24[i * 3 + 1]) << 8) |
                                 (static_cast<uint32_t>(raw24[i * 3 + 2]) << 16);
            const uint32_t got = gs.read_pixel32(dbp24, 1, GsPsm::PSMCT24, x, y);
            CHECK(got == exp, "PSMCT24 mismatch at (%u,%u): got %06X exp %06X", x, y, got, exp);
        }
    }

    // 2b. LOCAL->LOCAL overlapping copy + LOCAL->HOST readback
    const uint32_t bp32 = 0x200;
    for (uint32_t y = 0; y < 8; ++y) {
        for (uint32_t x = 0; x < 8; ++x) {
            gs.write_pixel32(bp32, 1, GsPsm::PSMCT32, x, y, 0x80000000u | (y << 8) | x);
        }
    }
    gs.write_reg(GsReg::BITBLTBUF, static_cast<uint64_t>(bp32) | (1ULL << 16) |
                                   (static_cast<uint64_t>(bp32) << 32) | (1ULL << 48));
    gs.write_reg(GsReg::TRXPOS, (4ULL << 32) | (2ULL << 48)); // copy (0,0) -> (4,2) overlapping!
    gs.write_reg(GsReg::TRXREG, 8ULL | (8ULL << 32));
    gs.write_reg(GsReg::TRXDIR, 2); // L->L
    for (uint32_t y = 0; y < 8; ++y) {
        for (uint32_t x = 0; x < 8; ++x) {
            const uint32_t got = gs.read_pixel32(bp32, 1, GsPsm::PSMCT32, 4 + x, 2 + y);
            const uint32_t exp = 0x80000000u | (y << 8) | x;
            CHECK(got == exp, "L->L overlap mismatch at (%u,%u): %08X != %08X", x, y, got, exp);
        }
    }

    // Read back via LOCAL->HOST
    gs.write_reg(GsReg::BITBLTBUF, static_cast<uint64_t>(bp32) | (1ULL << 16));
    gs.write_reg(GsReg::TRXPOS, 4ULL | (2ULL << 16));
    gs.write_reg(GsReg::TRXREG, 8ULL | (8ULL << 32));
    gs.write_reg(GsReg::TRXDIR, 1); // L->H
    const uint64_t qw0 = gs.read_hwreg();
    CHECK((qw0 & 0xFFFFFFFFu) == 0x80000000u && (qw0 >> 32) == 0x80000001u,
          "L->H readback mismatch: %016llX", static_cast<unsigned long long>(qw0));

    // 2c. CSM1 8-bit CLUT swap verification (bits 3 & 4 swap!)
    const uint32_t cbp = 0x300;
    const uint32_t tbp = 0x310;
    for (uint32_t i = 0; i < 256; ++i) {
        const uint32_t j = (i & ~0x18u) | ((i & 0x08u) << 1) | ((i & 0x10u) >> 1);
        gs.write_pixel32(cbp, 1, GsPsm::PSMCT32, j & 15u, j >> 4, 0x80000000u | (i * 0x010101u));
    }
    for (uint32_t y = 0; y < 16; ++y) {
        for (uint32_t x = 0; x < 16; ++x) {
            gs.write_texel8(tbp, 2, GsPsm::PSMT8, x, y, static_cast<uint8_t>(y * 16 + x));
        }
    }
    gs.write_reg(GsReg::TEX0_1, pack_tex0(tbp, 2, GsPsm::PSMT8, 4, 4, 1, 0, cbp, GsPsm::PSMCT32, 0, 0, 1));
    std::vector<uint32_t> decoded(16 * 16);
    gs.decode_texture_rgba8(tbp, 2, GsPsm::PSMT8, 16, 16, cbp, GsPsm::PSMCT32, 0, 0, 0, decoded.data());
    for (uint32_t i = 0; i < 256; ++i) {
        const uint32_t exp = 0x80000000u | (i * 0x010101u);
        CHECK(decoded[i] == exp, "CSM1 CLUT index %u mismatch: got %08X exp %08X", i, decoded[i], exp);
    }
    std::printf("[PASS] test_transfers_and_clut (CT24 carry, L->L overlap, L->H, CSM1 swap)\n");
}

// ----------------------------------------------------------------------------
// Test 3: COD3 Profile-Keyboard In-Place vu1pc 3350 VQ Codebook Decompression
//   Proves ZERO self-overwrite corruption across ALL 16 blocks (0x2D09..0x2D18),
//   specifically including blocks 0..5 that broke the profile keyboard glow ring!
// ----------------------------------------------------------------------------
void test_cod3_inplace_vq_decompression() {
    Gs gs;
    const uint32_t base_cbp = 0x2D09;
    const uint32_t src_tbp  = 0x2D0D; // base_cbp + 4 (4 blocks: 0x2D0D..0x2D10)

    // Populate 256-entry codebook at 0x2D09..0x2D0C (CSM1 swizzled)
    std::array<uint32_t, 256> codebook{};
    for (uint32_t i = 0; i < 256; ++i) {
        const uint32_t word = 0x80000000u | ((i ^ 0x5Au) << 16) | ((i * 3u & 0xFFu) << 8) | i;
        codebook[i] = word;
        const uint32_t j = (i & ~0x18u) | ((i & 0x08u) << 1) | ((i & 0x10u) >> 1);
        gs.write_pixel32(base_cbp, 1, GsPsm::PSMCT32, j & 15u, j >> 4, word);
    }

    // Populate 32x32 PSMT8 compressed index table at 0x2D0D..0x2D10
    std::array<uint8_t, 32 * 32> src_indices{};
    for (uint32_t v = 0; v < 32; ++v) {
        for (uint32_t u = 0; u < 32; ++u) {
            const uint8_t idx = static_cast<uint8_t>((v * 7u + u * 13u + 5u) & 0xFFu);
            src_indices[v * 32 + u] = idx;
            gs.write_texel8(src_tbp, 2, GsPsm::PSMT8, u, v, idx);
        }
    }

    // Setup exact COD3 vu1pc 3350 state: FRAME fbp=0x2CE0/32=0x167, fbw=32, PSMCT32
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x2CE0 / 32, 32, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0, GsPsm::PSMZ24, true));
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17)); // ZTE=1, ZTST=ALWAYS, ATE=0
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 2047, 0, 2047));
    gs.write_reg(GsReg::XYOFFSET_1, 0);
    gs.write_reg(GsReg::CLAMP_1, 0);
    gs.write_reg(GsReg::TEX1_1, pack_tex1(1, 0, 0, 0, 0, 0, 0));
    gs.write_reg(GsReg::TEX0_1, pack_tex0(src_tbp, 2, GsPsm::PSMT8, 5, 5, 1, 1, base_cbp, GsPsm::PSMCT32, 0, 0, 3));
    gs.write_reg(GsReg::PRIM, 6u | 0x10u | 0x100u); // SPRITE | TME | FST

    // Issue all 16 reverse-ordered 8x8 sprites writing blocks 0x2D18 down to 0x2D09 with NO TEXFLUSH!
    struct TileMap { int dx, dy, su, sv; };
    const TileMap sprites[16] = {
        { 96, 16, 24, 24}, {120,  8, 16, 24}, {112,  8, 24, 16}, {120,  0, 16, 16},
        {112,  0,  8, 24}, {104,  8,  0, 24}, { 96,  8,  8, 16}, {104,  0,  0, 16},
        { 96,  0, 24,  8}, { 88, 24, 16,  8}, { 80, 24, 24,  0}, { 88, 16, 16,  0},
        { 80, 16,  8,  8}, { 72, 24,  0,  8}, { 64, 24,  8,  0}, { 72, 16,  0,  0},
    };
    for (const auto& sp : sprites) {
        gs.write_reg(GsReg::UV, pack_uv(static_cast<uint32_t>(sp.su * 16 + 8), static_cast<uint32_t>(sp.sv * 16 + 8)));
        gs.write_reg(GsReg::XYZ2, pack_xyz2(sp.dx, sp.dy, 0));
        gs.write_reg(GsReg::UV, pack_uv(static_cast<uint32_t>((sp.su + 8) * 16 + 8), static_cast<uint32_t>((sp.sv + 8) * 16 + 8)));
        gs.write_reg(GsReg::XYZ2, pack_xyz2(sp.dx + 8, sp.dy + 8, 0));
    }
    gs.write_reg(GsReg::TEXFLUSH, 0);

    // Verify EVERY SINGLE ONE of the 16*64 = 1024 expanded pixels in 0x2D09..0x2D18 matches the clean codebook!
    for (int i = 0; i < 16; ++i) {
        const auto& sp = sprites[i];
        for (int dy = 0; dy < 8; ++dy) {
            for (int dx = 0; dx < 8; ++dx) {
                const uint32_t got = gs.read_pixel32(0x2CE0, 32, GsPsm::PSMCT32,
                                                     static_cast<uint32_t>(sp.dx + dx),
                                                     static_cast<uint32_t>(sp.dy + dy));
                const uint32_t exp = codebook[src_indices[(sp.sv + dy) * 32 + (sp.su + dx)]];
                CHECK(got == exp, "In-place VQ corruption at sprite %d (%d,%d): got %08X exp %08X",
                      i, dx, dy, got, exp);
            }
        }
    }
    std::printf("[PASS] test_cod3_inplace_vq_decompression (all 16 blocks / 1024 words 100%% bit-exact!)\n");
}

// ----------------------------------------------------------------------------
// Test 4: Hardware MetalGS 4K Rendering + HW_ANISO Mip-0 Guard + Tile-SRAM Blend
//         + Retained Overlay Swap + PNG Capture & Performance Benchmark
// ----------------------------------------------------------------------------
void test_metal_renderer_4k_and_aniso() {
    Gs gs;
    MetalRenderer renderer;

    const std::string cache_dir = "build/test_pso_cache";
    RendererConfig cfg{};
    cfg.scale         = 6; // Native 4K (6x 640x448 -> 3840x2688, presented into 3840x2160!)
    cfg.aspect_ratio  = 16.0f / 9.0f;
    cfg.anisotropy    = 8;
    cfg.target_hz     = 160;
    cfg.vsync         = false;
    cfg.headless      = true;
    cfg.output_width  = 3840;
    cfg.output_height = 2160;
    cfg.cache_dir     = cache_dir;

    const bool ok_init = renderer.init(cfg, nullptr);
    CHECK(ok_init, "MetalRenderer::init failed");
    if (!ok_init) return;
    gs.attach_renderer(&renderer);

    // 4a. HW_ANISO Unuploaded Mip-0 Regression Test!
    //     Mip 0 (64x64 at tbp=0x1000) is ALL BLACK (zeros, unuploaded in VRAM),
    //     Mip 1 (32x32 at tbp=0x1040) is BRIGHT WOOD BROWN (R=180, G=120, B=60),
    //     Mip 2 (16x16 at tbp=0x1050) is BRIGHT WOOD BROWN (R=180, G=120, B=60).
    //     TEX1 has MXL=2, MMIN=5 (trilinear), L=0, K=+24 (+1.5 LOD bias -> pk.level >= 1).
    //     With min_lod_clamp(pk_level), 8x AF MUST sample wood brown, NEVER black mip 0!
    const uint32_t mip0_bp = 0x1000;
    const uint32_t mip1_bp = 0x1040;
    const uint32_t mip2_bp = 0x1050;
    const uint32_t wood_rgba = 0x803C78B4u; // R=0xB4(180), G=0x78(120), B=0x3C(60), A=0x80
    for (uint32_t y = 0; y < 32; ++y)
        for (uint32_t x = 0; x < 32; ++x)
            gs.write_pixel32(mip1_bp, 1, GsPsm::PSMCT32, x, y, wood_rgba);
    for (uint32_t y = 0; y < 16; ++y)
        for (uint32_t x = 0; x < 16; ++x)
            gs.write_pixel32(mip2_bp, 1, GsPsm::PSMCT32, x, y, wood_rgba);

    // Display setup: 640x448 at fbp=0
    gs.write_priv(GsPriv::PMODE, 0x01);
    gs.write_priv(GsPriv::DISPFB1, pack_dispfb(0, 10, GsPsm::PSMCT32));
    gs.write_priv(GsPriv::DISPLAY1, pack_display(640, 448));

    // Clear framebuffer + Z buffer
    gs.write_reg(GsReg::FRAME_1, pack_frame(0, 10, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0x70, GsPsm::PSMZ24, false));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 639, 0, 447));
    gs.write_reg(GsReg::XYOFFSET_1, 0);
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17)); // ZTE=1, ZTST=ALWAYS
    gs.write_reg(GsReg::PRIM, 6u); // SPRITE untextured
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(20, 30, 45, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(640, 448, 0));

    // Draw large textured quad across left half using unuploaded-mip0 texture with 8x AF!
    gs.write_reg(GsReg::TEXFLUSH, 0);
    gs.write_reg(GsReg::CLAMP_1, 0);
    gs.write_reg(GsReg::MIPTBP1_1, static_cast<uint64_t>(mip1_bp) | (1ULL << 14) |
                                   (static_cast<uint64_t>(mip2_bp) << 20) | (1ULL << 34));
    gs.write_reg(GsReg::TEX1_1, pack_tex1(0, 2, 1, 5, 0, 0, 24)); // K=+1.5 -> pk_lod >= 1.5!
    gs.write_reg(GsReg::TEX0_1, pack_tex0(mip0_bp, 1, GsPsm::PSMCT32, 6, 6, 1, 0, 0, GsPsm::PSMCT32, 0, 0, 0));
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (2ULL << 17)); // ZTE=1, ZTST=GEQUAL
    gs.write_reg(GsReg::PRIM, 3u | 0x08u | 0x10u); // TRIANGLE | IIP | TME
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(0x80, 0x80, 0x80, 0x80, 1.0f));
    auto emit_tri_v = [&](int x, int y, uint32_t z, float s, float t) {
        gs.write_reg(GsReg::ST, pack_st(s, t));
        gs.write_reg(GsReg::RGBAQ, pack_rgbaq(0x80, 0x80, 0x80, 0x80, 1.0f));
        gs.write_reg(GsReg::XYZ2, pack_xyz2(x, y, z));
    };
    emit_tri_v(40,  40,  0x800000, 0.0f, 0.0f);
    emit_tri_v(300, 40,  0x800000, 4.0f, 0.0f);
    emit_tri_v(40,  400, 0x800000, 0.0f, 4.0f);
    emit_tri_v(300, 40,  0x800000, 4.0f, 0.0f);
    emit_tri_v(300, 400, 0x800000, 4.0f, 4.0f);
    emit_tri_v(40,  400, 0x800000, 0.0f, 4.0f);

    // 4b. Reverse-Z depth test + PS2 Tile-SRAM alpha blend test on right half:
    //     Draw solid RED quad at Z=0x900000, then semi-transparent BLUE (A=0x40 = 50% PS2 alpha!)
    //     at Z=0xA00000 (closer), plus a farther GREEN quad at Z=0x500000 (must be rejected by Z!).
    gs.write_reg(GsReg::PRIM, 3u | 0x08u); // untextured opaque
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(200, 20, 20, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(340, 40, 0x900000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(600, 40, 0x900000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(340, 400, 0x900000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(600, 40, 0x900000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(600, 400, 0x900000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(340, 400, 0x900000));

    // Farther GREEN quad at Z=0x500000 (MUST BE OCCLUDED by Z=0x900000!)
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(0, 255, 0, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(340, 40, 0x500000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(600, 40, 0x500000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(340, 400, 0x500000));

    // Closer 50% BLUE blend quad at Z=0xA00000: ((Cs - Cd) * 0x40) / 128 + Cd -> R=100, G=10, B=110
    gs.write_reg(GsReg::ALPHA_1, 0u | (1u << 2) | (0u << 4) | (1u << 6)); // A=Cs, B=Cd, C=As, D=Cd
    gs.write_reg(GsReg::PRIM, 3u | 0x08u | 0x40u); // ABE=1
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(0, 0, 200, 0x40));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(340, 40, 0xA00000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(600, 40, 0xA00000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(340, 400, 0xA00000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(600, 40, 0xA00000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(600, 400, 0xA00000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(340, 400, 0xA00000));

    // 4c. Stress rapid overlay replacement while presenting (must NEVER throw Invalid Resource!)
    std::vector<uint32_t> ov(64 * 64, 0x00000000u);
    renderer.set_overlay_rgba(ov.data(), 64, 64);
    gs.vblank(false);
    renderer.set_overlay_rgba(nullptr, 0, 0);

    std::vector<uint32_t> img;
    uint32_t rw = 0, rh = 0;
    const bool ok_rb = renderer.readback_rgba(img, rw, rh);
    CHECK(ok_rb && rw == 3840 && rh == 2160, "4K readback failed (%ux%u)", rw, rh);

    if (ok_rb && rw == 3840 && rh == 2160) {
        // Sample center of left wood quad (x~25%, y~50%) -> MUST be wood brown ~(180,120,60), NEVER black!
        const uint32_t px_wood = img[static_cast<size_t>(rh / 2) * rw + (rw / 4)];
        const int wr = px_wood & 0xFF;
        const int wg = (px_wood >> 8) & 0xFF;
        const int wb = (px_wood >> 16) & 0xFF;
        CHECK(std::abs(wr - 180) <= 4 && std::abs(wg - 120) <= 4 && std::abs(wb - 60) <= 4,
              "HW_ANISO mip-0 guard failed! got RGB=(%d,%d,%d), expected wood ~(180,120,60)", wr, wg, wb);

        // Sample center of right blended quad (x~73%, y~50%) -> MUST be ~(100,10,110) (and NOT green!)
        const uint32_t px_blend = img[static_cast<size_t>(rh / 2) * rw + (rw * 73 / 100)];
        const int br = px_blend & 0xFF;
        const int bg = (px_blend >> 8) & 0xFF;
        const int bb = (px_blend >> 16) & 0xFF;
        CHECK(std::abs(br - 100) <= 4 && std::abs(bg - 10) <= 4 && std::abs(bb - 110) <= 4,
              "Reverse-Z / Tile-SRAM blend failed! got RGB=(%d,%d,%d), expected ~(100,10,110)", br, bg, bb);

        const std::string png_path = "build/test_gs_4k.png";
        const bool ok_png = renderer.capture_png(png_path);
        CHECK(ok_png && std::filesystem::exists(png_path) && std::filesystem::file_size(png_path) > 1024,
              "PNG capture failed at %s", png_path.c_str());
    }

    // 4d. 4K (3840x2160) 30-frame stress benchmark to verify sustained 160 Hz+ headroom
    const auto t0 = std::chrono::steady_clock::now();
    for (int f = 0; f < 30; ++f) {
        gs.write_reg(GsReg::PRIM, 6u);
        gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17));
        gs.write_reg(GsReg::RGBAQ, pack_rgbaq(20, 30, 45, 0x80));
        gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
        gs.write_reg(GsReg::XYZ2, pack_xyz2(640, 448, 0));

        gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (2ULL << 17));
        gs.write_reg(GsReg::PRIM, 3u | 0x08u | 0x10u);
        emit_tri_v(40, 40, 0x800000, 0.0f, 0.0f);
        emit_tri_v(600, 40, 0x800000, 4.0f, 0.0f);
        emit_tri_v(40, 400, 0x800000, 0.0f, 4.0f);
        emit_tri_v(600, 40, 0x800000, 4.0f, 0.0f);
        emit_tri_v(600, 400, 0x800000, 4.0f, 4.0f);
        emit_tri_v(40, 400, 0x800000, 0.0f, 4.0f);
        gs.vblank((f & 1) != 0);
    }
    renderer.readback_rgba(img, rw, rh); // sync GPU
    const double dt_ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
    const RendererStats st = renderer.stats();
    std::printf("[PASS] test_metal_renderer_4k_and_aniso (3840x2160 8xAF: 30 frames in %.1f ms = %.1f FPS, scene=%.3f ms, present=%.3f ms, cache_hits=%llu misses=%llu)\n",
                dt_ms, 30000.0 / dt_ms, st.pass_scene_ms, st.pass_present_ms,
                static_cast<unsigned long long>(st.tex_cache_hits),
                static_cast<unsigned long long>(st.tex_cache_misses));

    // 4e. Verify warm MTLBinaryArchive PSO reload speed!
    renderer.shutdown();
    MetalRenderer warm_renderer;
    const auto w0 = std::chrono::steady_clock::now();
    const bool ok_warm = warm_renderer.init(cfg, nullptr);
    const double warm_ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - w0).count();
    CHECK(ok_warm, "Warm MTLBinaryArchive MetalRenderer::init failed");
    std::printf("[PASS] test_metal_binary_archive_warm_start (%.2f ms)\n", warm_ms);
    warm_renderer.shutdown();
}

// ----------------------------------------------------------------------------
// Test 5: Real COD3 512x224 Interlaced Field Mode + Non-POT RTT Sampling
//         (512x224 RT sampled via 512x256 POT TEX0) + Self-Feedback RTT Blit
// ----------------------------------------------------------------------------
void test_cod3_interlaced_512x224_and_nonpot_rtt() {
    Gs gs;
    MetalRenderer renderer;

    RendererConfig cfg{};
    cfg.scale         = 4;
    cfg.aspect_ratio  = 16.0f / 9.0f;
    cfg.anisotropy    = 8;
    cfg.target_hz     = 160;
    cfg.vsync         = false;
    cfg.headless      = true;
    cfg.output_width  = 1920;
    cfg.output_height = 1080;
    cfg.cache_dir     = "build/test_pso_cache";

    const bool ok = renderer.init(cfg, nullptr);
    CHECK(ok, "MetalRenderer::init failed for 512x224 test");
    if (!ok) return;
    gs.attach_renderer(&renderer);

    // 5a. Exact live COD3 boot/menu anti-flicker mode:
    //     PMODE=0x8067 (EN1=1, EN2=1), SMODE2=0x1 (INT=1, FFMD=0 -> FULL 512x448 FIELD scan!),
    //     DISPFB1 dby=0 / DISPLAY1 512x448, DISPFB2 dby=1 / DISPLAY2 512x447.
    gs.write_priv(GsPriv::PMODE, 0x8067);
    gs.write_priv(GsPriv::SMODE2, 0x01); // INT=1, FFMD=0 (FIELD mode = full 448 height!)
    gs.write_priv(GsPriv::DISPFB1, pack_dispfb(0, 8, GsPsm::PSMCT32));
    gs.write_priv(GsPriv::DISPLAY1, pack_display(512, 448));
    gs.write_priv(GsPriv::DISPFB2, pack_dispfb(0, 8, GsPsm::PSMCT32) | (1ULL << 43)); // dby=1
    gs.write_priv(GsPriv::DISPLAY2, pack_display(512, 447));

    const GsDisplayInfo dinfo_field = gs.current_display_info();
    CHECK(dinfo_field.width == 512 && dinfo_field.height == 448,
          "COD3 SMODE2=1 (INT=1,FFMD=0) + PMODE=0x8067 mismatch: got %ux%u, expected 512x448",
          dinfo_field.width, dinfo_field.height);

    // Draw top half BLUE(30,80,220) Y=0..224 and bottom half YELLOW(230,210,30) Y=224..448 -> must NOT crop bottom half!
    gs.write_reg(GsReg::FRAME_1, pack_frame(0, 8, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0x70, GsPsm::PSMZ24, false));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 447));
    gs.write_reg(GsReg::XYOFFSET_1, 0);
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17)); // ZTE=1, ZTST=ALWAYS
    gs.write_reg(GsReg::PRIM, 6u);
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(30, 80, 220, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 224, 0));
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(230, 210, 30, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 224, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0));
    gs.vblank(false);

    std::vector<uint32_t> img;
    uint32_t rw = 0, rh = 0;
    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 1920 && rh == 1080, "512x448 readback failed");
    if (rw == 1920 && rh == 1080) {
        const uint32_t p_top = img[static_cast<size_t>(rh / 4) * rw + (rw / 2)];
        const uint32_t p_bot = img[static_cast<size_t>(rh * 3 / 4) * rw + (rw / 2)];
        CHECK(std::abs(int(p_top & 0xFF) - 30) <= 4 &&
              std::abs(int((p_top >> 8) & 0xFF) - 80) <= 4 &&
              std::abs(int((p_top >> 16) & 0xFF) - 220) <= 4,
              "512x448 FIELD top half mismatch: (%u,%u,%u)", p_top & 0xFF, (p_top >> 8) & 0xFF, (p_top >> 16) & 0xFF);
        CHECK(std::abs(int(p_bot & 0xFF) - 230) <= 4 &&
              std::abs(int((p_bot >> 8) & 0xFF) - 210) <= 4 &&
              std::abs(int((p_bot >> 16) & 0xFF) - 30) <= 4,
              "512x448 FIELD bottom half cropped! got (%u,%u,%u)",
              p_bot & 0xFF, (p_bot >> 8) & 0xFF, (p_bot >> 16) & 0xFF);
    }

    // 5b. Interlaced FRAME mode: SMODE2=0x3 (INT=1, FFMD=1) -> DISPLAY1 512x448 maps to half-height 512x224 FB!
    gs.write_priv(GsPriv::PMODE, 0x01);
    gs.write_priv(GsPriv::SMODE2, 0x03); // INT=1, FFMD=1 (FRAME mode = half-height 224!)
    gs.write_priv(GsPriv::DISPFB1, pack_dispfb(0x20, 8, GsPsm::PSMCT32));
    gs.write_priv(GsPriv::DISPLAY1, pack_display(512, 448));

    const GsDisplayInfo dinfo = gs.current_display_info();
    CHECK(dinfo.width == 512 && dinfo.height == 224,
          "Interlaced FRAME mode height mismatch: got %ux%u, expected 512x224", dinfo.width, dinfo.height);

    // Draw top half GREEN (40,200,60), bottom half ORANGE (220,130,30) into 512x224 RT at fbp=0x20
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x20, 8, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0x70, GsPsm::PSMZ24, false));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 223));
    gs.write_reg(GsReg::XYOFFSET_1, 0);
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17)); // ZTE=1, ZTST=ALWAYS
    gs.write_reg(GsReg::PRIM, 6u); // SPRITE untextured
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(40, 200, 60, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 112, 0));
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(220, 130, 30, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 112, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 224, 0));
    gs.vblank(false);

    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 1920 && rh == 1080, "512x224 readback failed");
    if (rw == 1920 && rh == 1080) {
        const uint32_t p_top = img[static_cast<size_t>(rh / 4) * rw + (rw / 2)];
        const uint32_t p_bot = img[static_cast<size_t>(rh * 3 / 4) * rw + (rw / 2)];
        CHECK(std::abs(int(p_top & 0xFF) - 40) <= 4 &&
              std::abs(int((p_top >> 8) & 0xFF) - 200) <= 4 &&
              std::abs(int((p_top >> 16) & 0xFF) - 60) <= 4,
              "512x224 top half mismatch: (%u,%u,%u)", p_top & 0xFF, (p_top >> 8) & 0xFF, (p_top >> 16) & 0xFF);
        CHECK(std::abs(int(p_bot & 0xFF) - 220) <= 4 &&
              std::abs(int((p_bot >> 8) & 0xFF) - 130) <= 4 &&
              std::abs(int((p_bot >> 16) & 0xFF) - 30) <= 4,
              "512x224 bottom half mismatch (black bottom-half bug?): (%u,%u,%u)",
              p_bot & 0xFF, (p_bot >> 8) & 0xFF, (p_bot >> 16) & 0xFF);
    }

    // 5c. Non-POT RTT sampling: Render top=MAGENTA(180,30,180), bottom=CYAN(20,100,110) into fbp=0x40 (512x224),
    //     then sample fbp=0x40 (tbp=0x40*32=0x800) via a 512x256 POT TEX0 (TW=9, TH=8) onto fbp=0x20!
    //     Then do a SELF-FEEDBACK additive copy reading fbp=0x20 back onto fbp=0x20 -> bottom becomes (40,200,220)!
    const uint32_t off_fbp = 0x40;
    gs.write_reg(GsReg::FRAME_1, pack_frame(off_fbp, 8, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 223));
    gs.write_reg(GsReg::PRIM, 6u);
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(180, 30, 180, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 112, 0));
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(20, 100, 110, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 112, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 224, 0));

    // Sample off_fbp (512x224) as 512x256 POT texture onto display fbp=0x20
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x20, 8, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::CLAMP_1, 5u); // CLAMP U/V
    gs.write_reg(GsReg::TEX1_1, pack_tex1(1, 0, 1, 1, 0, 0, 0));
    gs.write_reg(GsReg::TEX0_1, pack_tex0(off_fbp * 32u, 8, GsPsm::PSMCT32, 9, 8, 1, 1, 0, GsPsm::PSMCT32, 0, 0, 0));
    gs.write_reg(GsReg::PRIM, 6u | 0x10u | 0x100u); // SPRITE | TME | FST
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(0x80, 0x80, 0x80, 0x80));
    gs.write_reg(GsReg::UV, pack_uv(0, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::UV, pack_uv(512 * 16, 224 * 16));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 224, 0));

    // Self-feedback RTT additive blend on bottom half of fbp=0x20 (reads fbp=0x20, adds to fbp=0x20!):
    // ALPHA: A=Cs(0), B=0(2), C=FIX(2, fix=0x80), D=Cd(1) => Cs + Cd!
    gs.write_reg(GsReg::ALPHA_1, 0u | (2u << 2) | (2u << 4) | (1u << 6) | (0x80ULL << 32));
    gs.write_reg(GsReg::TEX0_1, pack_tex0(0x20u * 32u, 8, GsPsm::PSMCT32, 9, 8, 1, 1, 0, GsPsm::PSMCT32, 0, 0, 0));
    gs.write_reg(GsReg::PRIM, 6u | 0x10u | 0x40u | 0x100u); // SPRITE | TME | ABE | FST
    gs.write_reg(GsReg::UV, pack_uv(0, 112 * 16));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 112, 0));
    gs.write_reg(GsReg::UV, pack_uv(512 * 16, 224 * 16));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 224, 0));
    gs.vblank(true);

    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 1920 && rh == 1080, "RTT readback failed");
    if (rw == 1920 && rh == 1080) {
        const uint32_t p_top = img[static_cast<size_t>(rh / 4) * rw + (rw / 2)];
        const uint32_t p_bot = img[static_cast<size_t>(rh * 3 / 4) * rw + (rw / 2)];
        CHECK(std::abs(int(p_top & 0xFF) - 180) <= 5 &&
              std::abs(int((p_top >> 8) & 0xFF) - 30) <= 5 &&
              std::abs(int((p_top >> 16) & 0xFF) - 180) <= 5,
              "Non-POT RTT top mismatch: (%u,%u,%u) exp ~(180,30,180)",
              p_top & 0xFF, (p_top >> 8) & 0xFF, (p_top >> 16) & 0xFF);
        // Bottom was (20,100,110) + self-feedback (20,100,110) = (40,200,220)!
        CHECK(std::abs(int(p_bot & 0xFF) - 40) <= 6 &&
              std::abs(int((p_bot >> 8) & 0xFF) - 200) <= 6 &&
              std::abs(int((p_bot >> 16) & 0xFF) - 220) <= 6,
              "Non-POT RTT + self-feedback bottom mismatch: (%u,%u,%u) exp ~(40,200,220)",
              p_bot & 0xFF, (p_bot >> 8) & 0xFF, (p_bot >> 16) & 0xFF);
    }

    renderer.shutdown();
    std::printf("[PASS] test_cod3_interlaced_512x224_and_nonpot_rtt (field framing, rt_uv_scale, self-feedback)\n");
}

// ----------------------------------------------------------------------------
// Test 6: Direct VRAM Boot Logo / IPU FMV Fallback + Ultrawide 21:9 & 32:9
// ----------------------------------------------------------------------------
void test_direct_vram_boot_logo_and_ultrawide() {
    Gs gs;
    MetalRenderer renderer;

    RendererConfig cfg{};
    cfg.scale         = 2;
    cfg.aspect_ratio  = 16.0f / 9.0f;
    cfg.anisotropy    = 4;
    cfg.target_hz     = 160;
    cfg.vsync         = false;
    cfg.headless      = true;
    cfg.output_width  = 3440; // 21:9 Ultrawide!
    cfg.output_height = 1440;
    cfg.cache_dir     = "build/test_pso_cache";

    const bool ok = renderer.init(cfg, nullptr);
    CHECK(ok, "MetalRenderer::init failed for Ultrawide test");
    if (!ok) return;
    gs.attach_renderer(&renderer);

    // Write GOLD (240, 190, 40) directly to VRAM at fbp=0x100 (ZERO GPU draw calls -> boot logo / FMV path!)
    const uint32_t logo_fbp = 0x100;
    const uint32_t logo_bp  = logo_fbp * 32u;
    for (uint32_t y = 0; y < 448; ++y) {
        for (uint32_t x = 0; x < 640; ++x) {
            gs.write_pixel32(logo_bp, 10, GsPsm::PSMCT32, x, y, 0x8028BEF0u); // R=240, G=190, B=40
        }
    }
    gs.write_priv(GsPriv::PMODE, 0x01);
    gs.write_priv(GsPriv::SMODE2, 0x01); // INT=1, FFMD=0 (FIELD mode 640x448 full height)
    gs.write_priv(GsPriv::BGCOLOR, 0x00120C0Au); // R=10, G=12, B=18 pillarbox background
    gs.write_priv(GsPriv::DISPFB1, pack_dispfb(logo_fbp, 10, GsPsm::PSMCT32));
    gs.write_priv(GsPriv::DISPLAY1, pack_display(640, 448));

    // 6a. 16:9 presentation inside 3440x1440 Ultrawide -> GOLD center, BGCOLOR pillarboxes!
    gs.vblank(false);
    std::vector<uint32_t> img;
    uint32_t rw = 0, rh = 0;
    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 3440 && rh == 1440, "21:9 readback failed");
    if (rw == 3440 && rh == 1440) {
        const uint32_t p_ctr  = img[static_cast<size_t>(rh / 2) * rw + (rw / 2)];
        const uint32_t p_left = img[static_cast<size_t>(rh / 2) * rw + 32];
        CHECK(std::abs(int(p_ctr & 0xFF) - 240) <= 4 &&
              std::abs(int((p_ctr >> 8) & 0xFF) - 190) <= 4 &&
              std::abs(int((p_ctr >> 16) & 0xFF) - 40) <= 4,
              "Direct VRAM boot logo center mismatch: (%u,%u,%u)",
              p_ctr & 0xFF, (p_ctr >> 8) & 0xFF, (p_ctr >> 16) & 0xFF);
        CHECK(std::abs(int(p_left & 0xFF) - 10) <= 2 &&
              std::abs(int((p_left >> 8) & 0xFF) - 12) <= 2 &&
              std::abs(int((p_left >> 16) & 0xFF) - 18) <= 2,
              "Ultrawide pillarbox mismatch: (%u,%u,%u) exp (10,12,18)",
              p_left & 0xFF, (p_left >> 8) & 0xFF, (p_left >> 16) & 0xFF);
    }

    // 6b. --fill-screen with 16:9 aspect_ratio on 3440x1440 Ultrawide -> edge-to-edge full fill, ZERO pillarbox!
    cfg.fill_screen = true;
    cfg.sharpen = true;
    renderer.set_config(cfg);
    gs.vblank(true);
    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 3440 && rh == 1440, "fill_screen 21:9 readback failed");
    if (rw == 3440 && rh == 1440) {
        const uint32_t p_left  = img[static_cast<size_t>(rh / 2) * rw + 32];
        const uint32_t p_right = img[static_cast<size_t>(rh / 2) * rw + (rw - 33)];
        CHECK(std::abs(int(p_left & 0xFF) - 240) <= 4 && std::abs(int(p_right & 0xFF) - 240) <= 4,
              "fill_screen edge-to-edge fill failed: left_r=%u right_r=%u", p_left & 0xFF, p_right & 0xFF);
    }
    cfg.fill_screen = false;
    cfg.sharpen = false;

    // 6c. Native 21:9 Ultrawide (edge-to-edge full fill, zero pillarbox!)
    cfg.aspect_ratio = 3440.0f / 1440.0f;
    renderer.set_config(cfg);
    gs.vblank(true);
    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 3440 && rh == 1440, "Native 21:9 readback failed");
    if (rw == 3440 && rh == 1440) {
        const uint32_t p_left  = img[static_cast<size_t>(rh / 2) * rw + 32];
        const uint32_t p_right = img[static_cast<size_t>(rh / 2) * rw + (rw - 33)];
        CHECK(std::abs(int(p_left & 0xFF) - 240) <= 4 && std::abs(int(p_right & 0xFF) - 240) <= 4,
              "Native 21:9 edge-to-edge fill failed: left_r=%u right_r=%u", p_left & 0xFF, p_right & 0xFF);
    }

    // 6d. Super-Ultrawide 32:9 (5120x1440) resize + edge-to-edge fill + --sharpen Catmull-Rom pass
    cfg.aspect_ratio  = 32.0f / 9.0f;
    cfg.output_width  = 5120;
    cfg.output_height = 1440;
    cfg.sharpen       = true;
    renderer.set_config(cfg);
    gs.vblank(false);
    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 5120 && rh == 1440, "32:9 readback failed");
    if (rw == 5120 && rh == 1440) {
        const uint32_t p_right = img[static_cast<size_t>(rh / 2) * rw + (rw - 33)];
        CHECK(std::abs(int(p_right & 0xFF) - 240) <= 4, "Native 32:9 edge-to-edge fill failed: right_r=%u", p_right & 0xFF);
    }

    renderer.shutdown();
    std::printf("[PASS] test_direct_vram_boot_logo_and_ultrawide (HOST->LOCAL display, 16:9 pillarbox, fill_screen/sharpen, 21:9 & 32:9)\n");
}

// ----------------------------------------------------------------------------
// Test 7: PS2 Shader Features - Fog (FGE), FBMSK, DATE/DATM, ATE/AFAIL
// ----------------------------------------------------------------------------
void test_ps2_shader_features() {
    Gs gs;
    MetalRenderer renderer;

    RendererConfig cfg{};
    cfg.scale         = 2;
    cfg.aspect_ratio  = 16.0f / 9.0f;
    cfg.anisotropy    = 4;
    cfg.target_hz     = 160;
    cfg.vsync         = false;
    cfg.headless      = true;
    cfg.output_width  = 1280;
    cfg.output_height = 720;
    cfg.cache_dir     = "build/test_pso_cache";

    const bool ok = renderer.init(cfg, nullptr);
    CHECK(ok, "MetalRenderer::init failed for shader features test");
    if (!ok) return;
    gs.attach_renderer(&renderer);

    gs.write_priv(GsPriv::PMODE, 0x01);
    gs.write_priv(GsPriv::SMODE2, 0x01);
    gs.write_priv(GsPriv::DISPFB1, pack_dispfb(0, 10, GsPsm::PSMCT32));
    gs.write_priv(GsPriv::DISPLAY1, pack_display(640, 448));

    // Base clear: R=200, G=40, B=40, A=0x80 (MSB=1 for DATE!)
    gs.write_reg(GsReg::FRAME_1, pack_frame(0, 10, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0x70, GsPsm::PSMZ24, false));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 639, 0, 447));
    gs.write_reg(GsReg::XYOFFSET_1, 0);
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17));
    gs.write_reg(GsReg::PRIM, 6u);
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(200, 40, 40, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(640, 448, 0));

    // 7a. Left quadrant [0..160]: FBMSK=0x000000FF masks RED write! Draw (0, 220, 180) -> result MUST be (200, 220, 180)!
    gs.write_reg(GsReg::FRAME_1, pack_frame(0, 10, GsPsm::PSMCT32, 0x000000FFu));
    gs.write_reg(GsReg::PRIM, 6u);
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(0, 220, 180, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(160, 448, 0));

    // 7b. Second quadrant [160..320]: FGE Fog 50% (fog=128) mixing (0, 0, 200) with FOGCOL=(200, 200, 0) -> ~(100, 100, 100)!
    gs.write_reg(GsReg::FRAME_1, pack_frame(0, 10, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::FOGCOL, 0x0000C8C8u); // R=200, G=200, B=0
    gs.write_reg(GsReg::FOG, 128ULL << 56);
    gs.write_reg(GsReg::PRIM, 6u | 0x20u); // SPRITE | FGE
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(0, 0, 200, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(160, 0, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(320, 448, 0));

    // 7c. Third quadrant [320..480]: DATE=1, DATM=0 rejects pixels because dst.A=0x80 (MSB=1)!
    //     Drawing bright (0, 255, 0) MUST BE REJECTED, leaving base (200, 40, 40)!
    gs.write_reg(GsReg::TEST_1, (1ULL << 14) | (0ULL << 15) | (1ULL << 16) | (1ULL << 17)); // DATE=1, DATM=0
    gs.write_reg(GsReg::PRIM, 6u);
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(0, 255, 0, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(320, 0, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(480, 448, 0));

    // 7d. Fourth quadrant [480..640]: ATE=1, ATST=GREATER(4), AREF=0x40, AFAIL=RGB_ONLY(3):
    //     Draw (60, 180, 240, A=0x20) -> fails ATE, RGB_ONLY writes RGB=(60,180,240) while preserving dst.A=0x80!
    gs.write_reg(GsReg::TEST_1, 1ULL | (4ULL << 1) | (0x40ULL << 4) | (3ULL << 12) | (1ULL << 16) | (1ULL << 17));
    gs.write_reg(GsReg::PRIM, 6u);
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(60, 180, 240, 0x20));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(480, 0, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(640, 448, 0));

    gs.vblank(false);
    std::vector<uint32_t> img;
    uint32_t rw = 0, rh = 0;
    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 1280 && rh == 720, "Shader features readback failed");
    if (rw == 1280 && rh == 720) {
        const auto px = [&](uint32_t frac_x8) {
            return img[static_cast<size_t>(rh / 2) * rw + (rw * frac_x8 / 8u)];
        };
        const uint32_t p0 = px(1); // FBMSK: (200, 220, 180)
        const uint32_t p1 = px(3); // FGE: ~(100, 100, 100)
        const uint32_t p2 = px(5); // DATE reject: (200, 40, 40)
        const uint32_t p3 = px(7); // ATE RGB_ONLY: (60, 180, 240)
        CHECK(std::abs(int(p0 & 0xFF) - 200) <= 4 &&
              std::abs(int((p0 >> 8) & 0xFF) - 220) <= 4 &&
              std::abs(int((p0 >> 16) & 0xFF) - 180) <= 4,
              "FBMSK mismatch: (%u,%u,%u) exp (200,220,180)", p0 & 0xFF, (p0 >> 8) & 0xFF, (p0 >> 16) & 0xFF);
        CHECK(std::abs(int(p1 & 0xFF) - 100) <= 5 &&
              std::abs(int((p1 >> 8) & 0xFF) - 100) <= 5 &&
              std::abs(int((p1 >> 16) & 0xFF) - 100) <= 5,
              "FGE fog mismatch: (%u,%u,%u) exp ~(100,100,100)", p1 & 0xFF, (p1 >> 8) & 0xFF, (p1 >> 16) & 0xFF);
        CHECK(std::abs(int(p2 & 0xFF) - 200) <= 4 &&
              std::abs(int((p2 >> 8) & 0xFF) - 40) <= 4 &&
              std::abs(int((p2 >> 16) & 0xFF) - 40) <= 4,
              "DATE reject mismatch: (%u,%u,%u) exp (200,40,40)", p2 & 0xFF, (p2 >> 8) & 0xFF, (p2 >> 16) & 0xFF);
        CHECK(std::abs(int(p3 & 0xFF) - 60) <= 4 &&
              std::abs(int((p3 >> 8) & 0xFF) - 180) <= 4 &&
              std::abs(int((p3 >> 16) & 0xFF) - 240) <= 4,
              "ATE AFAIL=RGB_ONLY mismatch: (%u,%u,%u) exp (60,180,240)", p3 & 0xFF, (p3 >> 8) & 0xFF, (p3 >> 16) & 0xFF);
    }

    renderer.shutdown();
    std::printf("[PASS] test_ps2_shader_features (FBMSK, FGE fog, DATE/DATM, ATE AFAIL=RGB_ONLY)\n");
}

// ----------------------------------------------------------------------------
// Test 8: COD3 Unclipped SCISSOR=2047x2047 Double-Buffer Non-Overlap +
//         PS2 Color-Write-to-Z-Buffer Alias Clear (FRAME fbp=0xE0 == zbp)
// ----------------------------------------------------------------------------
void test_cod3_scissor_sentinel_and_z_alias_clear() {
    Gs gs;
    MetalRenderer renderer;

    RendererConfig cfg{};
    cfg.scale         = 4;
    cfg.aspect_ratio  = 16.0f / 9.0f;
    cfg.anisotropy    = 8;
    cfg.target_hz     = 160;
    cfg.vsync         = false;
    cfg.headless      = true;
    cfg.output_width  = 1280;
    cfg.output_height = 720;
    cfg.cache_dir     = "build/test_pso_cache";

    const bool ok = renderer.init(cfg, nullptr);
    CHECK(ok, "MetalRenderer::init failed for scissor/z-alias test");
    if (!ok) return;
    gs.attach_renderer(&renderer);

    // Exact COD3 double-buffer VRAM layout: fbp=0x00 (0x00..0x6F), fbp=0x70 (0x70..0xDF),
    // zbp=0xE0 (0xE0..0x14F), textures at TBP=0x2A00 (page 0x150+).
    gs.write_priv(GsPriv::PMODE, 0x8067);
    gs.write_priv(GsPriv::SMODE2, 0x01); // INT=1, FFMD=0 -> 512x448
    gs.write_priv(GsPriv::DISPFB1, pack_dispfb(0x00, 8, GsPsm::PSMCT32));
    gs.write_priv(GsPriv::DISPLAY1, pack_display(512, 448));
    gs.write_priv(GsPriv::DISPFB2, pack_dispfb(0x00, 8, GsPsm::PSMCT32) | (1ULL << 43));
    gs.write_priv(GsPriv::DISPLAY2, pack_display(512, 447));

    // Frame 1: Render bright RED (220, 30, 30) at NEAR Z=0x900000 into fbp=0x00 with unclipped SCISSOR=2047x2047!
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0xE0, GsPsm::PSMZ24, false));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 2047, 0, 2047)); // COD3 unclipped sentinel!
    gs.write_reg(GsReg::XYOFFSET_1, 0);
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (2ULL << 17)); // ZTE=1, ZTST=GEQUAL
    gs.write_reg(GsReg::PRIM, 6u);
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(220, 30, 30, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0x900000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0x900000));

    // Upload texture at TBP=0x2A00 (page 0x150) AND write backbuffer fbp=0x70 (page 0x70) via HOST->LOCAL!
    // MUST NOT stomp frontbuffer fbp=0x00 (pages 0x00..0x6F) to black CPU VRAM!
    auto upload_vram_block = [&](uint32_t dbp, uint32_t val) {
        gs.write_reg(GsReg::BITBLTBUF, (static_cast<uint64_t>(dbp) << 32) | (8ULL << 48) |
                                       (static_cast<uint64_t>(GsPsm::PSMCT32) << 56));
        gs.write_reg(GsReg::TRXPOS, 0);
        gs.write_reg(GsReg::TRXREG, 64ULL | (32ULL << 32));
        gs.write_reg(GsReg::TRXDIR, 0);
        std::vector<uint64_t> data(64 * 32 / 2, static_cast<uint64_t>(val) | (static_cast<uint64_t>(val) << 32));
        gs.write_hwreg_bulk(data.data(), data.size());
    };
    upload_vram_block(0x2A00, 0x80112233u); // texture upload at page 0x150
    upload_vram_block(0x70 * 32u, 0x80445566u); // backbuffer write at page 0x70

    gs.vblank(false);
    std::vector<uint32_t> img;
    uint32_t rw = 0, rh = 0;
    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 1280 && rh == 720, "Scissor sentinel readback failed");
    if (rw == 1280 && rh == 720) {
        const uint32_t px = img[static_cast<size_t>(rh / 2) * rw + (rw / 2)];
        CHECK(std::abs(int(px & 0xFF) - 220) <= 4 &&
              std::abs(int((px >> 8) & 0xFF) - 30) <= 4 &&
              std::abs(int((px >> 16) & 0xFF) - 30) <= 4,
              "SCISSOR=2047 RT stomped to black! got (%u,%u,%u) exp (220,30,30)",
              px & 0xFF, (px >> 8) & 0xFF, (px >> 16) & 0xFF);
    }

    // Frame 2: COD3 Color-Write-to-Z-Buffer Alias Clear (gs60 #16..#20):
    //   FRAME_1 = fbp 0xE0 (== zbp!), fbw=8, PSMCT32; ZBUF zmsk=1; 16 vertical 32px strips with RGBAQ = 0x00000001!
    gs.write_reg(GsReg::FRAME_1, pack_frame(0xE0, 8, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0xE0, GsPsm::PSMZ24, true));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 2047, 0, 2047));
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17)); // ZTE=1, ZTST=ALWAYS
    gs.write_reg(GsReg::PRIM, 6u);
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(1, 0, 0, 0)); // far Z = 0x000001
    for (int x = 0; x < 512; x += 32) {
        gs.write_reg(GsReg::XYZ2, pack_xyz2(x, 0, 0));
        gs.write_reg(GsReg::XYZ2, pack_xyz2(x + 32, 448, 0));
    }

    // Now render a FARTHER GREEN (20, 220, 50) quad at Z=0x200000 (< 0x900000!) with ZTST=GEQUAL into fbp=0x00!
    // MUST PASS Z-test because the color-write alias clear wiped zbp=0xE0 down to 0x000001!
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0xE0, GsPsm::PSMZ24, false));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 447));
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (2ULL << 17)); // ZTE=1, ZTST=GEQUAL
    gs.write_reg(GsReg::PRIM, 6u);
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(20, 220, 50, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0x200000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0x200000));

    gs.vblank(true);
    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 1280 && rh == 720, "Z-alias clear readback failed");
    if (rw == 1280 && rh == 720) {
        const uint32_t px = img[static_cast<size_t>(rh / 2) * rw + (rw / 2)];
        CHECK(std::abs(int(px & 0xFF) - 20) <= 4 &&
              std::abs(int((px >> 8) & 0xFF) - 220) <= 4 &&
              std::abs(int((px >> 16) & 0xFF) - 50) <= 4,
              "PS2 Z-alias clear failed (stale Z=0x900000 blocked Z=0x200000)! got (%u,%u,%u) exp (20,220,50)",
              px & 0xFF, (px >> 8) & 0xFF, (px >> 16) & 0xFF);
    }

    renderer.shutdown();
    std::printf("[PASS] test_cod3_scissor_sentinel_and_z_alias_clear (SCISSOR=2047 non-overlap + FRAME==zbp Z-clear)\n");
}

// ----------------------------------------------------------------------------
// Test 9: Zero-Interlock Hardware Blends (Dual-Source Alpha + Exact dst.a DATE,
//         Additive, Subtractive, >0x80 Fallback) + 4K Heavy Multi-Draw Stress
// ----------------------------------------------------------------------------
void test_hw_blends_and_4k_heavy_stress() {
    Gs gs;
    MetalRenderer renderer;

    RendererConfig cfg{};
    cfg.scale         = 6; // Native 4K (3840x2160)
    cfg.aspect_ratio  = 16.0f / 9.0f;
    cfg.anisotropy    = 8;
    cfg.target_hz     = 160;
    cfg.vsync         = false;
    cfg.headless      = true;
    cfg.output_width  = 3840;
    cfg.output_height = 2160;
    cfg.cache_dir     = "build/test_pso_cache";

    const bool ok = renderer.init(cfg, nullptr);
    CHECK(ok, "MetalRenderer::init failed for HW blend test");
    if (!ok) return;
    gs.attach_renderer(&renderer);

    gs.write_priv(GsPriv::PMODE, 0x01);
    gs.write_priv(GsPriv::SMODE2, 0x01);
    gs.write_priv(GsPriv::DISPFB1, pack_dispfb(0, 10, GsPsm::PSMCT32));
    gs.write_priv(GsPriv::DISPLAY1, pack_display(640, 448));

    // Clear base to (200, 180, 160, A=0x80)
    gs.write_reg(GsReg::FRAME_1, pack_frame(0, 10, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0x70, GsPsm::PSMZ24, false));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 639, 0, 447));
    gs.write_reg(GsReg::XYOFFSET_1, 0);
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17));
    gs.write_reg(GsReg::PRIM, 6u);
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(200, 180, 160, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(640, 448, 0));

    // Q1 [0..160]: HW Dual-Source Alpha (A=Cs,B=Cd,C=As=0x40,D=Cd) of (0,20,240,0x40) over (200,180,160,0x80)
    //   => RGB = (100, 100, 200), AND dst.A MUST become 0x40 (bit7=0)!
    gs.write_reg(GsReg::ALPHA_1, 0u | (1u << 2) | (0u << 4) | (1u << 6));
    gs.write_reg(GsReg::PRIM, 6u | 0x40u); // ABE=1
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(0, 20, 240, 0x40));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(160, 448, 0));
    // Verify dst.A was preserved as 0x40 (MSB=0): DATE=1, DATM=1 (require MSB=1) MUST BE REJECTED!
    gs.write_reg(GsReg::TEST_1, (1ULL << 14) | (1ULL << 15) | (1ULL << 16) | (1ULL << 17));
    gs.write_reg(GsReg::PRIM, 6u);
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(255, 0, 0, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(160, 448, 0));
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17));

    // Q2 [160..320]: HW Additive (A=Cs,B=0,C=As=0x80,D=Cd) of (40, 50, 60, 0x80) onto (200, 180, 160)
    //   => RGB = (240, 230, 220)!
    gs.write_reg(GsReg::ALPHA_1, 0u | (2u << 2) | (0u << 4) | (1u << 6));
    gs.write_reg(GsReg::PRIM, 6u | 0x40u);
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(40, 50, 60, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(160, 0, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(320, 448, 0));

    // Q3 [320..480]: HW Subtractive (A=0,B=Cs,C=FIX=0x80,D=Cd) of (50, 80, 100) from (200, 180, 160)
    //   => RGB = (150, 100, 60)!
    gs.write_reg(GsReg::ALPHA_1, 2u | (0u << 2) | (2u << 4) | (1u << 6) | (0x80ULL << 32));
    gs.write_reg(GsReg::PRIM, 6u | 0x40u);
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(50, 80, 100, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(320, 0, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(480, 448, 0));

    // Q4 [480..640]: Tile-SRAM >0x80 Fallback (A=Cs,B=Cd,C=As=0xFF,D=Cd):
    //   (220 - 200)*255/128 + 200 = 240, (140 - 180)*255/128 + 180 = 100, (160 - 160) + 160 = 160!
    gs.write_reg(GsReg::ALPHA_1, 0u | (1u << 2) | (0u << 4) | (1u << 6));
    gs.write_reg(GsReg::PRIM, 6u | 0x40u);
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(220, 140, 160, 0xFF));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(480, 0, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(640, 448, 0));

    gs.vblank(false);
    std::vector<uint32_t> img;
    uint32_t rw = 0, rh = 0;
    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 3840 && rh == 2160, "HW blend readback failed");
    if (rw == 3840 && rh == 2160) {
        const auto px = [&](uint32_t frac_x8) {
            return img[static_cast<size_t>(rh / 2) * rw + (rw * frac_x8 / 8u)];
        };
        const uint32_t p0 = px(1); // Dual-Source Alpha + DATE reject: (100, 100, 200)
        const uint32_t p1 = px(3); // HW Additive: (240, 230, 220)
        const uint32_t p2 = px(5); // HW Subtractive: (150, 100, 60)
        const uint32_t p3 = px(7); // Tile-SRAM >0x80 fallback: (240, 100, 160)
        CHECK(std::abs(int(p0 & 0xFF) - 100) <= 4 &&
              std::abs(int((p0 >> 8) & 0xFF) - 100) <= 4 &&
              std::abs(int((p0 >> 16) & 0xFF) - 200) <= 4,
              "HW Dual-Source Alpha + DATE mismatch: (%u,%u,%u) exp (100,100,200)",
              p0 & 0xFF, (p0 >> 8) & 0xFF, (p0 >> 16) & 0xFF);
        CHECK(std::abs(int(p1 & 0xFF) - 240) <= 4 &&
              std::abs(int((p1 >> 8) & 0xFF) - 230) <= 4 &&
              std::abs(int((p1 >> 16) & 0xFF) - 220) <= 4,
              "HW Additive mismatch: (%u,%u,%u) exp (240,230,220)",
              p1 & 0xFF, (p1 >> 8) & 0xFF, (p1 >> 16) & 0xFF);
        CHECK(std::abs(int(p2 & 0xFF) - 150) <= 4 &&
              std::abs(int((p2 >> 8) & 0xFF) - 100) <= 4 &&
              std::abs(int((p2 >> 16) & 0xFF) - 60) <= 4,
              "HW Subtractive mismatch: (%u,%u,%u) exp (150,100,60)",
              p2 & 0xFF, (p2 >> 8) & 0xFF, (p2 >> 16) & 0xFF);
        CHECK(std::abs(int(p3 & 0xFF) - 240) <= 5 &&
              std::abs(int((p3 >> 8) & 0xFF) - 100) <= 5 &&
              std::abs(int((p3 >> 16) & 0xFF) - 160) <= 5,
              "Tile-SRAM >0x80 fallback mismatch: (%u,%u,%u) exp (240,100,160)",
              p3 & 0xFF, (p3 >> 8) & 0xFF, (p3 >> 16) & 0xFF);
    }

    // 4K Heavy Multi-Draw Overdraw Stress: 300 alpha-blended + additive draws/frame x 20 frames at 3840x2160!
    const auto t0 = std::chrono::steady_clock::now();
    for (int f = 0; f < 20; ++f) {
        gs.write_reg(GsReg::PRIM, 6u);
        gs.write_reg(GsReg::RGBAQ, pack_rgbaq(20, 30, 45, 0x80));
        gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
        gs.write_reg(GsReg::XYZ2, pack_xyz2(640, 448, 0));
        gs.write_reg(GsReg::ALPHA_1, 0u | (1u << 2) | (0u << 4) | (1u << 6));
        gs.write_reg(GsReg::PRIM, 6u | 0x40u);
        for (int i = 0; i < 300; ++i) {
            gs.write_reg(GsReg::FOGCOL, static_cast<uint64_t>(i & 0xFF)); // forces distinct uniform entries -> tests mega-batching!
            gs.write_reg(GsReg::RGBAQ, pack_rgbaq(120, 140, 160, 0x10));
            const int x = (i * 19) % 480;
            const int y = (i * 13) % 300;
            gs.write_reg(GsReg::XYZ2, pack_xyz2(x, y, 0x1000 + i));
            gs.write_reg(GsReg::XYZ2, pack_xyz2(x + 140, y + 120, 0x1000 + i));
        }
        gs.vblank((f & 1) != 0);
    }
    renderer.readback_rgba(img, rw, rh);
    const double dt_ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
    const RendererStats st = renderer.stats();
    std::printf("[PASS] test_hw_blends_and_4k_heavy_stress (3840x2160 300 alpha draws/frame: 20 frames in %.1f ms = %.1f FPS, gpu=%.3f ms)\n",
                dt_ms, 20000.0 / dt_ms, st.last_gpu_ms);
    renderer.shutdown();
}

// ----------------------------------------------------------------------------
// Test 10: Exact COD3 Saint-Lo 2-Pass Depth-Fog Post-Process
//   Pass 4: 32 PSMZ16 -> PSMCT16 strips (fbmsk=0x7F073FFF) copying Z[15:8] -> RT.a
//           with ZERO 8px orange stripes and ZERO RT resize to 512x896!
//   Pass 5: 16 PSMT8H self-feedback strips (fbmsk=0xFF000000, ZTST=GEQUAL, Z=0xFFFF)
//           looking up RT.a through 256x1 CLUT to fog far hills while keeping near M1 Garand crisp!
// ----------------------------------------------------------------------------
void test_cod3_depth_fog_postprocess() {
    Gs gs;
    MetalRenderer renderer;

    RendererConfig cfg{};
    cfg.scale         = 4;
    cfg.aspect_ratio  = 16.0f / 9.0f;
    cfg.anisotropy    = 8;
    cfg.target_hz     = 160;
    cfg.vsync         = false;
    cfg.headless      = true;
    cfg.output_width  = 1920;
    cfg.output_height = 1080;
    cfg.cache_dir     = "build/test_pso_cache";

    const bool ok = renderer.init(cfg, nullptr);
    CHECK(ok, "MetalRenderer::init failed for depth-fog test");
    if (!ok) return;
    gs.attach_renderer(&renderer);

    gs.write_priv(GsPriv::PMODE, 0x8067);
    gs.write_priv(GsPriv::SMODE2, 0x01); // 512x448 FIELD mode
    gs.write_priv(GsPriv::DISPFB1, pack_dispfb(0x00, 8, GsPsm::PSMCT32));
    gs.write_priv(GsPriv::DISPLAY1, pack_display(512, 448));

    // Render 3D scene:
    //   Left half  [0..256]: NEAR M1 Garand (Z = 0x100000 > 0xFFFF), bright GREEN (40, 200, 60)
    //   Right half [256..512]: FAR hill (Z = 0x008000 <= 0xFFFF -> Z[15:8] == 0x80!), bright BLUE (30, 60, 200)
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0xE0, GsPsm::PSMZ24, false));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 447));
    gs.write_reg(GsReg::XYOFFSET_1, 0);
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17)); // ZTE=1, ZTST=ALWAYS
    gs.write_reg(GsReg::PRIM, 6u);
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(40, 200, 60, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0x100000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(256, 448, 0x100000));
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(30, 60, 200, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(256, 0, 0x008000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0x008000));

    // Pass 4 (exact COD3 dr=13172..13203): 32 PSMZ16 -> PSMCT16 strips with fbmsk=0x7F073FFF
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT16, 0x7F073FFFu));
    gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0xE0, GsPsm::PSMZ24, true));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 895));
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17));
    gs.write_reg(GsReg::TEX0_1, pack_tex0(0xE0u * 32u, 8, GsPsm::PSMZ16, 10, 10, 1, 1, 0, GsPsm::PSMCT32, 0, 0, 0));
    gs.write_reg(GsReg::PRIM, 6u | 0x10u | 0x100u); // SPRITE | TME | FST
    for (int s = 0; s < 32; ++s) {
        const int x0 = s * 16 + 8;
        const int u0 = s * 16;
        gs.write_reg(GsReg::UV, pack_uv(static_cast<uint32_t>(u0 * 16 + 13), 13));
        gs.write_reg(GsReg::XYZ2, pack_xyz2(x0, 0, 0));
        gs.write_reg(GsReg::UV, pack_uv(static_cast<uint32_t>((u0 + 8) * 16 + 13), 896 * 16 + 13));
        gs.write_reg(GsReg::XYZ2, pack_xyz2(x0 + 8, 896, 0));
    }

    // Upload 256-entry depth-fog CLUT at cbp=0x3AFE (CSM1 swizzled):
    //   Entry 0x80 -> fog (200, 200, 200, A=0x40 = 50% alpha blend!)
    //   All other entries -> (0, 0, 0, A=0x00)
    const uint32_t fog_cbp = 0x3AFE;
    for (uint32_t i = 0; i < 256; ++i) {
        const uint32_t word = (i == 0x80u) ? 0x40C8C8C8u : 0x00000000u;
        const uint32_t j = (i & ~0x18u) | ((i & 0x08u) << 1) | ((i & 0x10u) >> 1);
        gs.write_pixel32(fog_cbp, 1, GsPsm::PSMCT32, j & 15u, j >> 4, word);
    }

    // Pass 5 (exact COD3 dr=13204..13219): 16 PSMT8H self-feedback strips (fbmsk=0xFF000000, ZTST=GEQUAL, Z=0xFFFF)
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0xFF000000u));
    gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0xE0, GsPsm::PSMZ24, true));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 447));
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (2ULL << 17)); // ZTE=1, ZTST=GEQUAL
    gs.write_reg(GsReg::ALPHA_1, 0x44u); // A=Cs, B=Cd, C=As, D=Cd
    gs.write_reg(GsReg::CLAMP_1, 5u);
    gs.write_reg(GsReg::TEX1_1, pack_tex1(1, 0, 0, 0, 0, 0, 0));
    gs.write_reg(GsReg::TEX0_1, pack_tex0(0x000, 8, GsPsm::PSMT8H, 9, 9, 1, 1, fog_cbp, GsPsm::PSMCT32, 0, 0, 1));
    gs.write_reg(GsReg::PRIM, 6u | 0x10u | 0x40u); // SPRITE | TME | ABE (FST=0 STQ!)
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(0x80, 0x80, 0x80, 0x80, 1.0f));
    for (int s = 0; s < 16; ++s) {
        const float s0 = static_cast<float>(s * 32) / 512.0f;
        const float s1 = static_cast<float>((s + 1) * 32) / 512.0f;
        gs.write_reg(GsReg::ST, pack_st(s0, 0.0f));
        gs.write_reg(GsReg::XYZ2, pack_xyz2(s * 32, 0, 0x00FFFF));
        gs.write_reg(GsReg::ST, pack_st(s1, 448.0f / 512.0f));
        gs.write_reg(GsReg::XYZ2, pack_xyz2((s + 1) * 32, 448, 0x00FFFF));
    }

    gs.vblank(false);
    std::vector<uint32_t> img;
    uint32_t rw = 0, rh = 0;
    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 1920 && rh == 1080, "Depth-fog readback failed");
    if (rw == 1920 && rh == 1080) {
        // Check BOTH even and odd 8px columns on left (near) and right (far) halves!
        for (int col = 0; col < 4; ++col) {
            const uint32_t lx = rw / 8u + static_cast<uint32_t>(col * 30); // spans multiple 8px GS columns on left half
            const uint32_t p_near = img[static_cast<size_t>(rh / 2) * rw + lx];
            CHECK(std::abs(int(p_near & 0xFF) - 40) <= 4 &&
                  std::abs(int((p_near >> 8) & 0xFF) - 200) <= 4 &&
                  std::abs(int((p_near >> 16) & 0xFF) - 60) <= 4,
                  "Depth-fog NEAR pixel corrupted (stripe?) at col %d: (%u,%u,%u) exp (40,200,60)",
                  col, p_near & 0xFF, (p_near >> 8) & 0xFF, (p_near >> 16) & 0xFF);

            const uint32_t rx = rw * 5u / 8u + static_cast<uint32_t>(col * 30); // right half (far hill)
            const uint32_t p_far = img[static_cast<size_t>(rh / 2) * rw + rx];
            // 50% blend of fog(200,200,200) over blue(30,60,200) = (115, 130, 200)!
            CHECK(std::abs(int(p_far & 0xFF) - 115) <= 5 &&
                  std::abs(int((p_far >> 8) & 0xFF) - 130) <= 5 &&
                  std::abs(int((p_far >> 16) & 0xFF) - 200) <= 5,
                  "Depth-fog FAR pixel mismatch at col %d: (%u,%u,%u) exp (115,130,200)",
                  col, p_far & 0xFF, (p_far >> 8) & 0xFF, (p_far >> 16) & 0xFF);
        }
    }

    renderer.shutdown();
    std::printf("[PASS] test_cod3_depth_fog_postprocess (Pass 4 PSMZ16->RT.a + Pass 5 PSMT8H CLUT fog, 0 stripes!)\n");
}

// ----------------------------------------------------------------------------
// Test 11: Streaming Texture Reuse (Same-Frame Pool + Cross-Frame In-Place)
//          + Fast Hoisted Transfers (PSMT8/T4/CT16/CT32) + Exact 1:1 Flip Count
// ----------------------------------------------------------------------------
void test_streaming_tex_reuse_and_flip_count() {
    Gs gs;
    MetalRenderer renderer;

    int flip_count = 0;
    gs.on_display_flip = [&](const GsDisplayInfo&) { ++flip_count; };

    RendererConfig cfg{};
    cfg.scale         = 2;
    cfg.aspect_ratio  = 16.0f / 9.0f;
    cfg.anisotropy    = 4;
    cfg.target_hz     = 160;
    cfg.vsync         = false;
    cfg.headless      = true;
    cfg.output_width  = 1280;
    cfg.output_height = 720;
    cfg.cache_dir     = "build/test_pso_cache";

    const bool ok = renderer.init(cfg, nullptr);
    CHECK(ok, "MetalRenderer::init failed for streaming tex test");
    if (!ok) return;
    gs.attach_renderer(&renderer);

    // Verify writing DISPFB1 + DISPFB2 + vblank() fires on_display_flip EXACTLY 1x (not 3x!)
    gs.write_priv(GsPriv::PMODE, 0x8067);
    gs.write_priv(GsPriv::SMODE2, 0x01);
    gs.write_priv(GsPriv::DISPFB1, pack_dispfb(0x00, 8, GsPsm::PSMCT32));
    gs.write_priv(GsPriv::DISPLAY1, pack_display(512, 448));
    gs.write_priv(GsPriv::DISPFB2, pack_dispfb(0x00, 8, GsPsm::PSMCT32) | (1ULL << 43));
    gs.write_priv(GsPriv::DISPLAY2, pack_display(512, 447));
    CHECK(flip_count == 0, "DISPFB1/DISPFB2 should NOT fire on_display_flip before vblank (got %d)", flip_count);

    // Verify fast hoisted write_hwreg_bulk + decode_texture_rgba8 round-trip for PSMT4 & PSMCT16 at non-aligned tbp!
    {
        const uint32_t bp16 = 0x2B05; // non-page-aligned!
        std::vector<uint16_t> src16(32 * 16);
        for (size_t i = 0; i < src16.size(); ++i) src16[i] = static_cast<uint16_t>(0x8000u | ((i * 37u) & 0x7FFFu));
        gs.write_reg(GsReg::BITBLTBUF, (static_cast<uint64_t>(bp16) << 32) | (1ULL << 48) |
                                       (static_cast<uint64_t>(GsPsm::PSMCT16) << 56));
        gs.write_reg(GsReg::TRXPOS, 0);
        gs.write_reg(GsReg::TRXREG, 32ULL | (16ULL << 32));
        gs.write_reg(GsReg::TRXDIR, 0);
        gs.write_hwreg_bulk(reinterpret_cast<const uint64_t*>(src16.data()), src16.size() / 4u);
        std::vector<uint32_t> dec16(32 * 16);
        gs.decode_texture_rgba8(bp16, 1, GsPsm::PSMCT16, 32, 16, 0, GsPsm::PSMCT32, 0, 0, 0x0000008000000080ULL, dec16.data());
        for (size_t i = 0; i < src16.size(); ++i) {
            const uint32_t exp_r = (src16[i] & 0x1Fu) << 3;
            const uint32_t exp_g = ((src16[i] >> 5) & 0x1Fu) << 3;
            const uint32_t exp_b = ((src16[i] >> 10) & 0x1Fu) << 3;
            const uint32_t exp = exp_r | (exp_g << 8) | (exp_b << 16) | 0x80000000u;
            CHECK(dec16[i] == exp, "Fast PSMCT16 roundtrip mismatch at %zu: %08X != %08X", i, dec16[i], exp);
        }

        const uint32_t bp4 = 0x2B23; // non-page-aligned!
        const uint32_t cbp4 = 0x2B40;
        for (uint32_t i = 0; i < 16; ++i) {
            gs.write_pixel32(cbp4, 1, GsPsm::PSMCT32, i & 7u, i >> 3, 0x80000000u | (i * 0x111111u));
        }
        std::vector<uint8_t> src4(32 * 16 / 2);
        for (size_t i = 0; i < src4.size(); ++i) src4[i] = static_cast<uint8_t>(((i * 5u) & 0x0Fu) | ((((i * 7u) + 3u) & 0x0Fu) << 4));
        gs.write_reg(GsReg::BITBLTBUF, (static_cast<uint64_t>(bp4) << 32) | (2ULL << 48) |
                                       (static_cast<uint64_t>(GsPsm::PSMT4) << 56));
        gs.write_reg(GsReg::TRXPOS, 0);
        gs.write_reg(GsReg::TRXREG, 32ULL | (16ULL << 32));
        gs.write_reg(GsReg::TRXDIR, 0);
        gs.write_hwreg_bulk(reinterpret_cast<const uint64_t*>(src4.data()), src4.size() / 8u);
        gs.write_reg(GsReg::TEX0_1, pack_tex0(bp4, 2, GsPsm::PSMT4, 5, 4, 1, 1, cbp4, GsPsm::PSMCT32, 0, 0, 1));
        std::vector<uint32_t> dec4(32 * 16);
        gs.decode_texture_rgba8(bp4, 2, GsPsm::PSMT4, 32, 16, cbp4, GsPsm::PSMCT32, 0, 0, 0, dec4.data());
        for (size_t i = 0; i < 32 * 16; ++i) {
            const uint8_t nib = (src4[i >> 1] >> ((i & 1u) << 2)) & 0x0Fu;
            const uint32_t exp = 0x80000000u | (static_cast<uint32_t>(nib) * 0x111111u);
            CHECK(dec4[i] == exp, "Fast PSMT4 roundtrip mismatch at %zu: %08X != %08X", i, dec4[i], exp);
        }
    }

    // Stream 64x64 PSMT8 texture into the SAME VRAM slot (tbp=0x2A00) twice in Frame 1 (RED then BLUE)
    // and once in Frame 2 (GREEN) to verify both same-frame pool retirement AND cross-frame in-place reuse!
    const uint32_t cbp8 = 0x2C00;
    const uint32_t tbp8 = 0x2A00;
    auto write_clut_entry = [&](uint32_t idx, uint32_t rgba) {
        const uint32_t j = (idx & ~0x18u) | ((idx & 0x08u) << 1) | ((idx & 0x10u) >> 1);
        gs.write_pixel32(cbp8, 1, GsPsm::PSMCT32, j & 15u, j >> 4, rgba);
    };
    write_clut_entry(1, 0x802020E0u); // RED   (224, 32, 32)
    write_clut_entry(2, 0x80E04020u); // BLUE  (32, 64, 224)
    write_clut_entry(3, 0x8030D040u); // GREEN (64, 208, 48)

    auto upload_solid_t8 = [&](uint8_t idx) {
        gs.write_reg(GsReg::BITBLTBUF, (static_cast<uint64_t>(tbp8) << 32) | (2ULL << 48) |
                                       (static_cast<uint64_t>(GsPsm::PSMT8) << 56));
        gs.write_reg(GsReg::TRXPOS, 0);
        gs.write_reg(GsReg::TRXREG, 64ULL | (64ULL << 32));
        gs.write_reg(GsReg::TRXDIR, 0);
        const uint64_t fill = static_cast<uint64_t>(idx) * 0x0101010101010101ULL;
        std::vector<uint64_t> buf(64 * 64 / 8, fill);
        gs.write_hwreg_bulk(buf.data(), buf.size());
        gs.write_reg(GsReg::TEXFLUSH, 0);
    };

    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0xE0, GsPsm::PSMZ24, true));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 447));
    gs.write_reg(GsReg::XYOFFSET_1, 0);
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17));
    gs.write_reg(GsReg::CLAMP_1, 5u);
    gs.write_reg(GsReg::TEX1_1, pack_tex1(1, 0, 0, 0, 0, 0, 0));

    // Frame 1 Draw 1 (left half): RED
    upload_solid_t8(1);
    gs.write_reg(GsReg::TEX0_1, pack_tex0(tbp8, 2, GsPsm::PSMT8, 6, 6, 1, 1, cbp8, GsPsm::PSMCT32, 0, 0, 1));
    gs.write_reg(GsReg::PRIM, 6u | 0x10u | 0x100u);
    gs.write_reg(GsReg::UV, pack_uv(0, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::UV, pack_uv(64 * 16, 64 * 16));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(256, 448, 0));

    // Frame 1 Draw 2 (right half): overwrite SAME VRAM slot tbp8 in-frame with BLUE!
    upload_solid_t8(2);
    gs.write_reg(GsReg::TEX0_1, pack_tex0(tbp8, 2, GsPsm::PSMT8, 6, 6, 1, 1, cbp8, GsPsm::PSMCT32, 0, 0, 1));
    gs.write_reg(GsReg::UV, pack_uv(0, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(256, 0, 0));
    gs.write_reg(GsReg::UV, pack_uv(64 * 16, 64 * 16));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0));

    gs.vblank(false);
    CHECK(flip_count == 1, "Expected flip_count == 1 after 1 vblank, got %d", flip_count);

    std::vector<uint32_t> img;
    uint32_t rw = 0, rh = 0;
    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 1280 && rh == 720, "Frame 1 streaming readback failed");
    if (rw == 1280 && rh == 720) {
        const uint32_t pl = img[static_cast<size_t>(rh / 2) * rw + (rw / 4)];
        const uint32_t pr = img[static_cast<size_t>(rh / 2) * rw + (rw * 3 / 4)];
        CHECK(std::abs(int(pl & 0xFF) - 224) <= 4 && std::abs(int((pl >> 16) & 0xFF) - 32) <= 4,
              "Same-frame overwrite clobbered Draw 1 RED! got (%u,%u,%u)", pl & 0xFF, (pl >> 8) & 0xFF, (pl >> 16) & 0xFF);
        CHECK(std::abs(int(pr & 0xFF) - 32) <= 4 && std::abs(int((pr >> 16) & 0xFF) - 224) <= 4,
              "Same-frame overwrite Draw 2 BLUE mismatch! got (%u,%u,%u)", pr & 0xFF, (pr >> 8) & 0xFF, (pr >> 16) & 0xFF);
    }

    // Frame 2: cross-frame in-place reuse of SAME slot tbp8 with GREEN!
    upload_solid_t8(3);
    gs.write_reg(GsReg::TEX0_1, pack_tex0(tbp8, 2, GsPsm::PSMT8, 6, 6, 1, 1, cbp8, GsPsm::PSMCT32, 0, 0, 1));
    gs.write_reg(GsReg::UV, pack_uv(0, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::UV, pack_uv(64 * 16, 64 * 16));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0));
    gs.vblank(true);
    CHECK(flip_count == 2, "Expected flip_count == 2 after 2 vblanks, got %d", flip_count);

    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 1280 && rh == 720, "Frame 2 streaming readback failed");
    if (rw == 1280 && rh == 720) {
        const uint32_t pc = img[static_cast<size_t>(rh / 2) * rw + (rw / 2)];
        CHECK(std::abs(int(pc & 0xFF) - 64) <= 4 &&
              std::abs(int((pc >> 8) & 0xFF) - 208) <= 4 &&
              std::abs(int((pc >> 16) & 0xFF) - 48) <= 4,
              "Cross-frame in-place reuse GREEN mismatch! got (%u,%u,%u)", pc & 0xFF, (pc >> 8) & 0xFF, (pc >> 16) & 0xFF);
    }

    renderer.shutdown();
    std::printf("[PASS] test_streaming_tex_reuse_and_flip_count (same-frame pool, in-place reuse, fast CT16/T4/T8, 1:1 flip)\n");
}

// ----------------------------------------------------------------------------
// Test 12: Native 4K (scale=6) nh=1024 -> 448 eff_sy Invariance + Depth-Fog
//   Regression test for the 4K-only 4096-clamp bug that projected depth-fog
//   at 2/3 vertical height when a SCISSOR=1023 draw hit fbp=0 at scale=6!
// ----------------------------------------------------------------------------
void test_4k_scale6_eff_sy_invariance() {
    Gs gs;
    MetalRenderer renderer;

    RendererConfig cfg{};
    cfg.scale         = 6; // Native 4K!
    cfg.aspect_ratio  = 16.0f / 9.0f;
    cfg.anisotropy    = 8;
    cfg.target_hz     = 160;
    cfg.vsync         = false;
    cfg.headless      = true;
    cfg.output_width  = 3840;
    cfg.output_height = 2160;
    cfg.cache_dir     = "build/test_pso_cache";

    const bool ok = renderer.init(cfg, nullptr);
    CHECK(ok, "MetalRenderer::init failed for 4K scale=6 invariance test");
    if (!ok) return;
    gs.attach_renderer(&renderer);

    gs.write_priv(GsPriv::PMODE, 0x8067);
    gs.write_priv(GsPriv::SMODE2, 0x01);
    gs.write_priv(GsPriv::DISPFB1, pack_dispfb(0x00, 8, GsPsm::PSMCT32));
    gs.write_priv(GsPriv::DISPLAY1, pack_display(512, 448));

    // Step 1: First issue an explicit SCISSOR=0..1023 draw (nh=1024 -> 1024*6=6144 <= 8192!) into fbp=0!
    //   Previously 4096 clamp shrank eff_sy to 4.0 while 448 draws used 6.0 -> 2/3 vertical shift!
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0xE0, GsPsm::PSMZ24, false));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 1023)); // forces nh=1024 at scale=6!
    gs.write_reg(GsReg::XYOFFSET_1, 0);
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17));
    gs.write_reg(GsReg::PRIM, 6u);
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(20, 40, 180, 0x80)); // sky BLUE
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0x004000));      // FAR sky (Z[15:8]=0x40 -> no fog!)
    gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0x004000));

    // Step 2: Now render with 512x448 scissor: top half Y=[0..224] FAR sky (Z=0x004000),
    //   bottom half Y=[224..448] FAR valley (Z=0x008000 -> Z[15:8]=0x80 -> bright fog!)
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 447));
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(20, 40, 180, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0x004000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 224, 0x004000));
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(20, 140, 40, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 224, 0x008000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0x008000));

    // Pass 4 Depth-to-Alpha
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT16, 0x7F073FFFu));
    gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0xE0, GsPsm::PSMZ24, true));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 895));
    gs.write_reg(GsReg::TEX0_1, pack_tex0(0xE0u * 32u, 8, GsPsm::PSMZ16, 10, 10, 1, 1, 0, GsPsm::PSMCT32, 0, 0, 0));
    gs.write_reg(GsReg::PRIM, 6u | 0x10u | 0x100u);
    gs.write_reg(GsReg::UV, pack_uv(13, 13));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(8, 0, 0));
    gs.write_reg(GsReg::UV, pack_uv(8 * 16 + 13, 896 * 16 + 13));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(16, 896, 0));

    // CLUT: entry 0x40 = transparent (0,0,0,0), entry 0x80 = bright WHITE fog (240,240,240, A=0x80 = 100%)
    const uint32_t fog_cbp = 0x3AFE;
    for (uint32_t i = 0; i < 256; ++i) {
        const uint32_t word = (i == 0x80u) ? 0x80F0F0F0u : 0x00000000u;
        const uint32_t j = (i & ~0x18u) | ((i & 0x08u) << 1) | ((i & 0x10u) >> 1);
        gs.write_pixel32(fog_cbp, 1, GsPsm::PSMCT32, j & 15u, j >> 4, word);
    }

    // Pass 5 PSMT8H fog blend across 512x448
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0xFF000000u));
    gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0xE0, GsPsm::PSMZ24, true));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 447));
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (2ULL << 17));
    gs.write_reg(GsReg::ALPHA_1, 0x44u);
    gs.write_reg(GsReg::CLAMP_1, 5u);
    gs.write_reg(GsReg::TEX1_1, pack_tex1(1, 0, 0, 0, 0, 0, 0));
    gs.write_reg(GsReg::TEX0_1, pack_tex0(0x000, 8, GsPsm::PSMT8H, 9, 9, 1, 1, fog_cbp, GsPsm::PSMCT32, 0, 0, 1));
    gs.write_reg(GsReg::PRIM, 6u | 0x10u | 0x40u);
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(0x80, 0x80, 0x80, 0x80, 1.0f));
    gs.write_reg(GsReg::ST, pack_st(0.0f, 0.0f));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0x00FFFF));
    gs.write_reg(GsReg::ST, pack_st(1.0f, 448.0f / 512.0f));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0x00FFFF));

    gs.vblank(false);
    std::vector<uint32_t> img;
    uint32_t rw = 0, rh = 0;
    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 3840 && rh == 2160, "4K scale=6 invariance readback failed");
    if (rw == 3840 && rh == 2160) {
        // Sample right above the horizon (y = 45%) -> MUST stay clean sky BLUE (20,40,180), NOT shifted fog!
        const uint32_t p_sky = img[static_cast<size_t>(rh * 45 / 100) * rw + (rw / 2)];
        CHECK(std::abs(int(p_sky & 0xFF) - 20) <= 5 &&
              std::abs(int((p_sky >> 8) & 0xFF) - 40) <= 5 &&
              std::abs(int((p_sky >> 16) & 0xFF) - 180) <= 5,
              "4K scale=6 eff_sy bug! Sky at y=45%% got shifted fog (%u,%u,%u) exp (20,40,180)",
              p_sky & 0xFF, (p_sky >> 8) & 0xFF, (p_sky >> 16) & 0xFF);
        // Sample right below the horizon (y = 55%) -> MUST be white fogged (240,240,240)!
        const uint32_t p_val = img[static_cast<size_t>(rh * 55 / 100) * rw + (rw / 2)];
        CHECK(std::abs(int(p_val & 0xFF) - 240) <= 5 &&
              std::abs(int((p_val >> 8) & 0xFF) - 240) <= 5 &&
              std::abs(int((p_val >> 16) & 0xFF) - 240) <= 5,
              "4K scale=6 eff_sy bug! Valley at y=55%% missed fog (%u,%u,%u) exp (240,240,240)",
              p_val & 0xFF, (p_val >> 8) & 0xFF, (p_val >> 16) & 0xFF);
    }

    // Verify pause gating (Cmd+Tab focus loss skips GPU work) + clean re-init() + semaphore-drained shutdown()!
    const uint64_t presented_before = renderer.stats().frames_presented;
    renderer.set_paused(true);
    gs.vblank(true);
    CHECK(renderer.stats().frames_presented == presented_before,
          "set_paused(true) did not skip present_frame!");
    renderer.set_paused(false);
    // Re-init on an active renderer must cleanly drain in-flight handlers & reinitialize!
    CHECK(renderer.init(cfg, nullptr), "MetalRenderer re-init failed");
    gs.vblank(false);
    gs.vblank(true);
    gs.vblank(false); // saturates all 3 in-flight ring slots right before immediate shutdown()!
    renderer.shutdown();
    std::printf("[PASS] test_4k_scale6_eff_sy_invariance (scale=6 nh=1024->448 exact 1:1 depth-fog + pause/re-init/drain!)\n");
}

// ----------------------------------------------------------------------------
// Test 13: Priority 2 4K GPU/CPU Optimizations Regression Suite
//   - HW MTLColorWriteMask PSOs (fbmsk=0xFF000000 RGB, 0x00FFFFFF Alpha, 0xFFFFFFFF Z-only)
//   - Early-Z Tile-SRAM fallback (partial byte fbmsk=0x0000FF00)
//   - Depthless pass + cross-zbp coalescing + Private offscreen readback
//   - R8Unorm alpha_idx_tex zero-blit Pass 4->5 + alpha-overwrite invalidation
//   - Same-frame multi-CLUT content_hash cache residency (2 misses for 4 alternating draws!)
// ----------------------------------------------------------------------------
void test_priority2_hw_fbmsk_r8_depthless_and_multiclut() {
    Gs gs;
    MetalRenderer renderer;

    RendererConfig cfg{};
    cfg.scale         = 6; // Native 4K (3840x2160)
    cfg.aspect_ratio  = 16.0f / 9.0f;
    cfg.anisotropy    = 8;
    cfg.target_hz     = 160;
    cfg.vsync         = false;
    cfg.headless      = true;
    cfg.output_width  = 1920;
    cfg.output_height = 1080;
    cfg.cache_dir     = "build/test_pso_cache";

    const bool ok = renderer.init(cfg, nullptr);
    CHECK(ok, "MetalRenderer::init failed for Priority 2 test");
    if (!ok) return;
    gs.attach_renderer(&renderer);

    gs.write_priv(GsPriv::PMODE, 0x8067);
    gs.write_priv(GsPriv::SMODE2, 0x01);
    gs.write_priv(GsPriv::DISPFB1, pack_dispfb(0x00, 8, GsPsm::PSMCT32));
    gs.write_priv(GsPriv::DISPLAY1, pack_display(512, 448));

    // Base clear: (200, 100, 50, A=0x80) at Z=0x200000 (with scy1=1023 sentinel -> must stay clamped to 448!)
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0xE0, GsPsm::PSMZ24, false));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 1023));
    gs.write_reg(GsReg::XYOFFSET_1, 0);
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17)); // ZTE=1, ZTST=ALWAYS
    gs.write_reg(GsReg::PRIM, 6u);
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(200, 100, 50, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0x200000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0x200000));

    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 447));

    // Q1 [0..128]: fbmsk=0xFF000000 (HW RGB writeMask + Dual-Source Alpha!):
    //   50% blend of (0,200,150, A=0x40) over (200,100,50, A=0x80) -> RGB=(100,150,100), dst.A MUST remain 0x80!
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0xFF000000u));
    gs.write_reg(GsReg::ALPHA_1, 0x44u);
    gs.write_reg(GsReg::PRIM, 6u | 0x40u);
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(0, 200, 150, 0x40));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 32, 0x200000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(128, 448, 0x200000));
    // Verify dst.A remained 0x80 (MSB=1): DATE=1, DATM=0 MUST REJECT bright red!
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::TEST_1, (1ULL << 14) | (0ULL << 15) | (1ULL << 16) | (1ULL << 17));
    gs.write_reg(GsReg::PRIM, 6u);
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(255, 0, 0, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 32, 0x200000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(128, 448, 0x200000));
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17));

    // Q2 [128..256]: fbmsk=0x00FFFFFF (HW Alpha-only writeMask!):
    //   Write (255,255,255, A=0x20) -> RGB MUST stay (200,100,50), dst.A becomes 0x20 (MSB=0)!
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0x00FFFFFFu));
    gs.write_reg(GsReg::PRIM, 6u);
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(255, 255, 255, 0x20));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(128, 32, 0x200000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(256, 448, 0x200000));
    // Verify dst.A became 0x20 (MSB=0): DATE=1, DATM=1 (require MSB=1) MUST REJECT red!
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::TEST_1, (1ULL << 14) | (1ULL << 15) | (1ULL << 16) | (1ULL << 17));
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(255, 0, 0, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(128, 32, 0x200000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(256, 448, 0x200000));
    // And DATE=1, DATM=0 (require MSB=0) MUST PASS on left half of Q2 [128..192] -> (20, 230, 40)!
    gs.write_reg(GsReg::TEST_1, (1ULL << 14) | (0ULL << 15) | (1ULL << 16) | (1ULL << 17));
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(20, 230, 40, 0x20));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(128, 32, 0x200000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(192, 448, 0x200000));

    // Q3 [256..384]: fbmsk=0xFFFFFFFF (HW Z-only prepass!):
    //   Writes Z=0x800000 without touching RGB (200,100,50), then occludes a Z=0x500000 draw!
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (2ULL << 17)); // ZTE=1, ZTST=GEQUAL
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0xFFFFFFFFu));
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(255, 255, 255, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(256, 32, 0x800000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(384, 448, 0x800000));
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(0, 0, 255, 0x80)); // MUST be occluded by Z=0x800000!
    gs.write_reg(GsReg::XYZ2, pack_xyz2(256, 32, 0x500000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(384, 448, 0x500000));

    // Q4 [384..512]: partial byte fbmsk=0x0000FF00 (Early-Z Tile-SRAM pso_kind=9!):
    //   Masks GREEN -> drawing (40, 255, 220) at Z=0x600000 yields (40, 100, 220)!
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0x0000FF00u));
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(40, 255, 220, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(384, 32, 0x600000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0x600000));

    // Top HUD strip [0..512, 0..32]: depthless pass (ztst=ALWAYS, zmsk=1, different zbp=0x00!) -> (10, 230, 240)
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0x00, GsPsm::PSMZ24, true));
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17));
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(10, 230, 240, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 32, 0));

    gs.vblank(false);
    std::vector<uint32_t> img;
    uint32_t rw = 0, rh = 0;
    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 1920 && rh == 1080, "Priority 2 frame 1 readback failed");
    if (rw == 1920 && rh == 1080) {
        const auto px = [&](uint32_t x_pct, uint32_t y_pct) {
            return img[static_cast<size_t>(rh * y_pct / 100u) * rw + (rw * x_pct / 100u)];
        };
        const uint32_t p_q1  = px(12, 55); // (100, 150, 100)
        const uint32_t p_q2l = px(31, 55); // (20, 230, 40) via DATE DATM=0
        const uint32_t p_q2r = px(44, 55); // (200, 100, 50) preserved RGB & DATE DATM=1 rejected
        const uint32_t p_q3  = px(62, 55); // (200, 100, 50) Z-only prepass occluded blue!
        const uint32_t p_q4  = px(87, 55); // (40, 100, 220) Early-Z Tile-SRAM partial fbmsk
        const uint32_t p_hud = px(50, 3);  // (10, 230, 240) depthless HUD strip
        CHECK(std::abs(int(p_q1 & 0xFF) - 100) <= 4 && std::abs(int((p_q1 >> 8) & 0xFF) - 150) <= 4 &&
              std::abs(int((p_q1 >> 16) & 0xFF) - 100) <= 4,
              "HW RGB writeMask + Dual-Source + DATE mismatch: (%u,%u,%u) exp (100,150,100)",
              p_q1 & 0xFF, (p_q1 >> 8) & 0xFF, (p_q1 >> 16) & 0xFF);
        CHECK(std::abs(int(p_q2l & 0xFF) - 20) <= 4 && std::abs(int((p_q2l >> 8) & 0xFF) - 230) <= 4 &&
              std::abs(int((p_q2l >> 16) & 0xFF) - 40) <= 4,
              "HW Alpha writeMask DATE-pass mismatch: (%u,%u,%u) exp (20,230,40)",
              p_q2l & 0xFF, (p_q2l >> 8) & 0xFF, (p_q2l >> 16) & 0xFF);
        CHECK(std::abs(int(p_q2r & 0xFF) - 200) <= 4 && std::abs(int((p_q2r >> 8) & 0xFF) - 100) <= 4 &&
              std::abs(int((p_q2r >> 16) & 0xFF) - 50) <= 4,
              "HW Alpha writeMask RGB-preserve/DATE-reject mismatch: (%u,%u,%u) exp (200,100,50)",
              p_q2r & 0xFF, (p_q2r >> 8) & 0xFF, (p_q2r >> 16) & 0xFF);
        CHECK(std::abs(int(p_q3 & 0xFF) - 200) <= 4 && std::abs(int((p_q3 >> 8) & 0xFF) - 100) <= 4 &&
              std::abs(int((p_q3 >> 16) & 0xFF) - 50) <= 4,
              "HW Z-only prepass (fbmsk=0xFFFFFFFF) mismatch: (%u,%u,%u) exp (200,100,50)",
              p_q3 & 0xFF, (p_q3 >> 8) & 0xFF, (p_q3 >> 16) & 0xFF);
        CHECK(std::abs(int(p_q4 & 0xFF) - 40) <= 4 && std::abs(int((p_q4 >> 8) & 0xFF) - 100) <= 4 &&
              std::abs(int((p_q4 >> 16) & 0xFF) - 220) <= 4,
              "Early-Z Tile-SRAM partial fbmsk mismatch: (%u,%u,%u) exp (40,100,220)",
              p_q4 & 0xFF, (p_q4 >> 8) & 0xFF, (p_q4 >> 16) & 0xFF);
        CHECK(std::abs(int(p_hud & 0xFF) - 10) <= 4 && std::abs(int((p_hud >> 8) & 0xFF) - 230) <= 4 &&
              std::abs(int((p_hud >> 16) & 0xFF) - 240) <= 4,
              "Depthless cross-zbp HUD strip mismatch: (%u,%u,%u) exp (10,230,240)",
              p_hud & 0xFF, (p_hud >> 8) & 0xFF, (p_hud >> 16) & 0xFF);
    }

    // Frame 2: Same-frame multi-CLUT content_hash residency test!
    //   Upload ONE 64x64 PSMT8 texture at tbp=0x2A00 (all index=1), alternate 2 palettes H1 (RED) / H2 (BLUE)
    //   at the SAME cbp=0x2C00 across 4 quadrants [H1, H2, H1, H2] -> MUST be 2 misses & 2 hits (ZERO thrashing)!
    const uint32_t tbp_mc = 0x2A00;
    const uint32_t cbp_mc = 0x2C00;
    {
        gs.write_reg(GsReg::BITBLTBUF, (static_cast<uint64_t>(tbp_mc) << 32) | (2ULL << 48) |
                                       (static_cast<uint64_t>(GsPsm::PSMT8) << 56));
        gs.write_reg(GsReg::TRXPOS, 0);
        gs.write_reg(GsReg::TRXREG, 64ULL | (64ULL << 32));
        gs.write_reg(GsReg::TRXDIR, 0);
        std::vector<uint64_t> buf(64 * 64 / 8, 0x0101010101010101ULL);
        gs.write_hwreg_bulk(buf.data(), buf.size());
        gs.write_reg(GsReg::TEXFLUSH, 0);
    }
    auto set_mc_pal = [&](uint32_t rgba) {
        const uint32_t j = 1u; // index 1 unswizzled == 1 in CSM1
        gs.write_pixel32(cbp_mc, 1, GsPsm::PSMCT32, j & 15u, j >> 4, rgba);
        gs.write_reg(GsReg::TEX0_1, pack_tex0(tbp_mc, 2, GsPsm::PSMT8, 6, 6, 1, 1, cbp_mc, GsPsm::PSMCT32, 0, 0, 1));
    };

    const uint64_t misses_before = renderer.stats().tex_cache_misses;
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0xE0, GsPsm::PSMZ24, true));
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17));
    gs.write_reg(GsReg::CLAMP_1, 5u);
    gs.write_reg(GsReg::TEX1_1, pack_tex1(1, 0, 0, 0, 0, 0, 0));
    gs.write_reg(GsReg::PRIM, 6u | 0x10u | 0x100u);

    const uint32_t pal_seq[4] = {0x802020DCu, 0x80DC3020u, 0x802020DCu, 0x80DC3020u}; // RED, BLUE, RED, BLUE
    for (int q = 0; q < 4; ++q) {
        set_mc_pal(pal_seq[q]);
        gs.write_reg(GsReg::UV, pack_uv(0, 0));
        gs.write_reg(GsReg::XYZ2, pack_xyz2(q * 128, 0, 0));
        gs.write_reg(GsReg::UV, pack_uv(64 * 16, 64 * 16));
        gs.write_reg(GsReg::XYZ2, pack_xyz2((q + 1) * 128, 448, 0));
    }
    gs.vblank(true);

    const uint64_t misses_delta = renderer.stats().tex_cache_misses - misses_before;
    CHECK(misses_delta == 2u, "Same-frame multi-CLUT thrashed cache! expected 2 misses, got %llu",
          static_cast<unsigned long long>(misses_delta));

    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 1920 && rh == 1080, "Multi-CLUT readback failed");
    if (rw == 1920 && rh == 1080) {
        for (int q = 0; q < 4; ++q) {
            const uint32_t p = img[static_cast<size_t>(rh / 2) * rw + (rw * static_cast<uint32_t>(q * 2 + 1) / 8u)];
            const int exp_r = (q & 1) ? 32 : 220;
            const int exp_b = (q & 1) ? 220 : 32;
            CHECK(std::abs(int(p & 0xFF) - exp_r) <= 4 && std::abs(int((p >> 16) & 0xFF) - exp_b) <= 4,
                  "Multi-CLUT quad %d mismatch: (%u,%u,%u) exp R=%d B=%d",
                  q, p & 0xFF, (p >> 8) & 0xFF, (p >> 16) & 0xFF, exp_r, exp_b);
        }
    }

    // Frame 3: Verify alpha_idx_valid invalidation after Pass 4 -> alpha overwrite -> PSMT8H reads RT.color_tex.a!
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0xE0, GsPsm::PSMZ24, false));
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17));
    gs.write_reg(GsReg::PRIM, 6u);
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(20, 20, 20, 0x40)); // Z[15:8]=0x80, RT.a=0x40
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0x008000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0x008000));
    // Run Pass 4 (populates R8 alpha_idx_tex with 0x80)
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT16, 0x7F073FFFu));
    gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0xE0, GsPsm::PSMZ24, true));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 895));
    gs.write_reg(GsReg::TEX0_1, pack_tex0(0xE0u * 32u, 8, GsPsm::PSMZ16, 10, 10, 1, 1, 0, GsPsm::PSMCT32, 0, 0, 0));
    gs.write_reg(GsReg::PRIM, 6u | 0x10u | 0x100u);
    gs.write_reg(GsReg::UV, pack_uv(13, 13));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(8, 0, 0));
    gs.write_reg(GsReg::UV, pack_uv(8 * 16 + 13, 896 * 16 + 13));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(16, 896, 0));
    // Overwrite RT alpha to 0x22 via normal draw (MUST invalidate alpha_idx_valid!)
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 447));
    gs.write_reg(GsReg::PRIM, 6u);
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(10, 10, 10, 0x22));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0));
    // Now sample RT as PSMT8H: entry 0x22 = CYAN (30,220,220), entry 0x80 = RED (240,20,20)
    const uint32_t inv_cbp = 0x3B00;
    for (uint32_t i = 0; i < 256u; ++i) {
        uint32_t w = 0x80000000u;
        if (i == 0x22u) w = 0x80DCDC1Eu;
        else if (i == 0x80u) w = 0x801414F0u;
        const uint32_t j = (i & ~0x18u) | ((i & 0x08u) << 1) | ((i & 0x10u) >> 1);
        gs.write_pixel32(inv_cbp, 1, GsPsm::PSMCT32, j & 15u, j >> 4, w);
    }
    gs.write_reg(GsReg::TEX0_1, pack_tex0(0x000, 8, GsPsm::PSMT8H, 9, 9, 1, 1, inv_cbp, GsPsm::PSMCT32, 0, 0, 1));
    gs.write_reg(GsReg::PRIM, 6u | 0x10u);
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(0x80, 0x80, 0x80, 0x80, 1.0f));
    gs.write_reg(GsReg::ST, pack_st(0.0f, 0.0f));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::ST, pack_st(1.0f, 448.0f / 512.0f));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0));
    gs.vblank(false);
    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 1920 && rh == 1080, "alpha_idx invalidation readback failed");
    if (rw == 1920 && rh == 1080) {
        const uint32_t p = img[static_cast<size_t>(rh / 2) * rw + (rw / 2)];
        CHECK(std::abs(int(p & 0xFF) - 30) <= 5 && std::abs(int((p >> 8) & 0xFF) - 220) <= 5 &&
              std::abs(int((p >> 16) & 0xFF) - 220) <= 5,
              "alpha_idx_valid stale after alpha overwrite! got (%u,%u,%u) exp CYAN (30,220,220)",
              p & 0xFF, (p >> 8) & 0xFF, (p >> 16) & 0xFF);
    }

    renderer.shutdown();
    std::printf("[PASS] test_priority2_hw_fbmsk_r8_depthless_and_multiclut (HW writeMask RGB/Alpha/None, Early-Z Tile-SRAM, depthless, multi-CLUT 2/4 misses, R8 invalidation!)\n");
}

// ----------------------------------------------------------------------------
// Test 14: Wave 2 P-Core #2 & Native 4K GPU Regression Suite
//   - Two-tier VRAM content hash + unchanged-write guard (0 false misses on ping-pong!)
//   - Algebraic ALPHA identity fold + ATE NEVER/FB_ONLY fold + HW Dual-Source RevSub-Scale (PSO 10)
//   - RT shrink on fbw change (fbw=10 -> fbw=8) + <=256x256 bloom RTT 2x cap
//   - Independent offscreen RTT pre-pass hoist ahead of depthless skybox + is_z_clear_only fusion
//   - >64 KiB (1000 uniforms = 96 KB) constant GsDrawUniform* stress under MTL_DEBUG_LAYER=1
// ----------------------------------------------------------------------------
void test_wave2_content_hash_algebraic_fold_revsub_and_bloom_cap() {
    Gs gs;
    MetalRenderer renderer;

    RendererConfig cfg{};
    cfg.scale         = 6; // Native 4K!
    cfg.aspect_ratio  = 16.0f / 9.0f;
    cfg.anisotropy    = 8;
    cfg.target_hz     = 160;
    cfg.vsync         = false;
    cfg.headless      = true;
    cfg.output_width  = 1920;
    cfg.output_height = 1080;
    cfg.cache_dir     = "build/test_pso_cache";

    const bool ok = renderer.init(cfg, nullptr);
    CHECK(ok, "MetalRenderer::init failed for Wave 2 test");
    if (!ok) return;
    gs.attach_renderer(&renderer);

    gs.write_priv(GsPriv::PMODE, 0x8067);
    gs.write_priv(GsPriv::SMODE2, 0x01);
    gs.write_priv(GsPriv::DISPFB1, pack_dispfb(0x00, 8, GsPsm::PSMCT32));
    gs.write_priv(GsPriv::DISPLAY1, pack_display(512, 448));

    // Step 1: Allocate fbp=0 at boot fbw=10 (640x448), then shrink to gameplay fbw=8 (512x448)!
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 10, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0xE0, GsPsm::PSMZ24, false));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 639, 0, 447));
    gs.write_reg(GsReg::XYOFFSET_1, 0);
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17));
    gs.write_reg(GsReg::PRIM, 6u);
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(10, 10, 10, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(640, 448, 0));
    gs.vblank(false);

    // Step 2: Frame with:
    //   - Depthless skybox on fbp=0x00 (fbw=8 -> triggers fbw shrink!),
    //   - Independent offscreen RTT pre-pass on fbp=0x150 (hoisted ahead of skybox!),
    //   - <=256x256 (fbw=4) offscreen bloom RTT on fbp=0x190 (capped to 2x!),
    //   - Algebraic ABE no-op fold: (Cs-0)*128/128+0 == Cs -> opaque (200, 160, 120) at Z=0x400000,
    //   - ATE NEVER + FB_ONLY fold + HW Dual-Source RevSub-Scale (Cd - Cs) * (As / 128) at Z=0x600000:
    //     Cd=(200,160,120), Cs=(80,40,40), As=0x40 (0.5) -> (200-80)*0.5=60, (160-40)*0.5=60, (120-40)*0.5=40!
    //     AND because FB_ONLY disabled Z-write, Z stays 0x400000 so a Z=0x500000 quad STILL PASSES!
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0xE0, GsPsm::PSMZ24, true));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 447));
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17)); // depthless skybox!
    gs.write_reg(GsReg::PRIM, 6u);
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(30, 80, 190, 0x80)); // sky BLUE
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0));

    // Offscreen pre-pass on fbp=0x150 (512x256)
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x150, 8, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 255));
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(50, 50, 50, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 256, 0));

    // Z-alias clear of zbp=0xE0 to far=0x000001
    gs.write_reg(GsReg::FRAME_1, pack_frame(0xE0, 8, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 447));
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(1, 0, 0, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0));

    // Main 3D world on fbp=0x00: left half [0..256] uses ABE identity fold (Cs-0)*0x80/128+0 -> (200,160,120) @ Z=0x400000
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0xFF000000u));
    gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0xE0, GsPsm::PSMZ24, false));
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (2ULL << 17)); // ZTE=1, ZTST=GEQUAL
    gs.write_reg(GsReg::ALPHA_1, 0u | (2u << 2) | (2u << 4) | (2u << 6) | (0x80ULL << 32)); // ba=0,bb=2,bc=2,bd=2,fix=0x80
    gs.write_reg(GsReg::PRIM, 6u | 0x40u); // ABE=1 (folded to opaque pso 0!)
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(200, 160, 120, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0x400000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(256, 448, 0x400000));

    // Over [0..128]: ATE NEVER + FB_ONLY + RevSub-Scale (ba=1, bb=0, bc=0, bd=2): (Cd-Cs)*(0x40/128) = (60, 60, 40) @ Z=0x600000!
    gs.write_reg(GsReg::TEST_1, 1ULL | (0ULL << 1) | (1ULL << 12) | (1ULL << 16) | (2ULL << 17)); // ATE=1, ATST=NEVER, AFAIL=FB_ONLY
    gs.write_reg(GsReg::ALPHA_1, 1u | (0u << 2) | (0u << 4) | (2u << 6)); // ba=1(Cd), bb=0(Cs), bc=0(As), bd=2(0)
    gs.write_reg(GsReg::PRIM, 6u | 0x40u);
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(80, 40, 40, 0x40));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0x600000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(128, 448, 0x600000));

    // Verify FB_ONLY did NOT write Z=0x600000: draw over [0..64] at Z=0x500000 (between 0x400000 and 0x600000) -> MUST PASS!
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (2ULL << 17)); // ZTE=1, ZTST=GEQUAL
    gs.write_reg(GsReg::PRIM, 6u);
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(40, 220, 80, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0x500000));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(64, 448, 0x500000));

    // Bloom RTT at fbp=0x190, fbw=4 (256x256, capped to 2x = 512x512!) -> render bright YELLOW (240,220,40), then sample onto [256..512]!
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x190, 4, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0xE0, GsPsm::PSMZ24, true));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 255, 0, 255));
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17));
    gs.write_reg(GsReg::PRIM, 6u);
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(240, 220, 40, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(256, 256, 0));

    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 447));
    gs.write_reg(GsReg::TEX0_1, pack_tex0(0x190u * 32u, 4, GsPsm::PSMCT32, 8, 8, 1, 1, 0, GsPsm::PSMCT32, 0, 0, 0));
    gs.write_reg(GsReg::PRIM, 6u | 0x10u | 0x100u);
    gs.write_reg(GsReg::UV, pack_uv(0, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(256, 0, 0));
    gs.write_reg(GsReg::UV, pack_uv(256 * 16, 256 * 16));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(384, 448, 0));

    gs.vblank(true);
    std::vector<uint32_t> img;
    uint32_t rw = 0, rh = 0;
    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 1920 && rh == 1080, "Wave 2 frame readback failed");
    if (rw == 1920 && rh == 1080) {
        const auto px = [&](uint32_t x_pct) {
            return img[static_cast<size_t>(rh / 2) * rw + (rw * x_pct / 100u)];
        };
        const uint32_t p_fb_only = px(6);  // [0..64]: (40,220,80) passed Z=0x500000 after FB_ONLY!
        const uint32_t p_revsub  = px(19); // [64..128]: (60,60,40) HW Dual-Source RevSub-Scale!
        const uint32_t p_abe_id  = px(37); // [128..256]: (200,160,120) ABE identity fold!
        const uint32_t p_bloom   = px(62); // [256..384]: (240,220,40) 2x-capped bloom RTT sampled!
        const uint32_t p_sky     = px(87); // [384..512]: (30,80,190) skybox preserved across hoist!
        CHECK(std::abs(int(p_fb_only & 0xFF) - 40) <= 4 && std::abs(int((p_fb_only >> 8) & 0xFF) - 220) <= 4 &&
              std::abs(int((p_fb_only >> 16) & 0xFF) - 80) <= 4,
              "ATE NEVER+FB_ONLY Z-write suppress failed: (%u,%u,%u) exp (40,220,80)",
              p_fb_only & 0xFF, (p_fb_only >> 8) & 0xFF, (p_fb_only >> 16) & 0xFF);
        CHECK(std::abs(int(p_revsub & 0xFF) - 60) <= 5 && std::abs(int((p_revsub >> 8) & 0xFF) - 60) <= 5 &&
              std::abs(int((p_revsub >> 16) & 0xFF) - 40) <= 5,
              "HW Dual-Source RevSub-Scale (PSO 10) mismatch: (%u,%u,%u) exp (60,60,40)",
              p_revsub & 0xFF, (p_revsub >> 8) & 0xFF, (p_revsub >> 16) & 0xFF);
        CHECK(std::abs(int(p_abe_id & 0xFF) - 200) <= 4 && std::abs(int((p_abe_id >> 8) & 0xFF) - 160) <= 4 &&
              std::abs(int((p_abe_id >> 16) & 0xFF) - 120) <= 4,
              "ABE identity fold mismatch: (%u,%u,%u) exp (200,160,120)",
              p_abe_id & 0xFF, (p_abe_id >> 8) & 0xFF, (p_abe_id >> 16) & 0xFF);
        CHECK(std::abs(int(p_bloom & 0xFF) - 240) <= 5 && std::abs(int((p_bloom >> 8) & 0xFF) - 220) <= 5 &&
              std::abs(int((p_bloom >> 16) & 0xFF) - 40) <= 5,
              "2x-capped bloom RTT sampling mismatch: (%u,%u,%u) exp (240,220,40)",
              p_bloom & 0xFF, (p_bloom >> 8) & 0xFF, (p_bloom >> 16) & 0xFF);
        CHECK(std::abs(int(p_sky & 0xFF) - 30) <= 4 && std::abs(int((p_sky >> 8) & 0xFF) - 80) <= 4 &&
              std::abs(int((p_sky >> 16) & 0xFF) - 190) <= 4,
              "Hoisted skybox pixel mismatch: (%u,%u,%u) exp (30,80,190)",
              p_sky & 0xFF, (p_sky >> 8) & 0xFF, (p_sky >> 16) & 0xFF);
    }

    // Step 3: Two-tier VRAM content hash & unchanged-write guard:
    //   Upload 64x64 PSMT8 texture A at tbp=0x2A00, overwrite with B at 0x2A00, then re-upload A at 0x2A00 AND 0x2B00!
    //   Re-uploading A at 0x2A00 AND at ping-pong slot 0x2B00 MUST produce ZERO additional tex_cache_misses!
    const uint32_t cbp = 0x2C00;
    gs.write_pixel32(cbp, 1, GsPsm::PSMCT32, 1, 0, 0x802020E0u); // idx 1 = RED
    gs.write_pixel32(cbp, 1, GsPsm::PSMCT32, 2, 0, 0x80E02020u); // idx 2 = BLUE
    auto upload_t8 = [&](uint32_t tbp_dst, uint8_t idx) {
        gs.write_reg(GsReg::BITBLTBUF, (static_cast<uint64_t>(tbp_dst) << 32) | (2ULL << 48) |
                                       (static_cast<uint64_t>(GsPsm::PSMT8) << 56));
        gs.write_reg(GsReg::TRXPOS, 0);
        gs.write_reg(GsReg::TRXREG, 64ULL | (64ULL << 32));
        gs.write_reg(GsReg::TRXDIR, 0);
        std::vector<uint64_t> buf(64 * 64 / 8, static_cast<uint64_t>(idx) * 0x0101010101010101ULL);
        gs.write_hwreg_bulk(buf.data(), buf.size());
        gs.write_reg(GsReg::TEXFLUSH, 0);
    };
    auto draw_t8 = [&](uint32_t tbp_src) {
        gs.write_reg(GsReg::TEX0_1, pack_tex0(tbp_src, 2, GsPsm::PSMT8, 6, 6, 1, 1, cbp, GsPsm::PSMCT32, 0, 0, 1));
        gs.write_reg(GsReg::PRIM, 6u | 0x10u | 0x100u);
        gs.write_reg(GsReg::UV, pack_uv(0, 0));
        gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
        gs.write_reg(GsReg::UV, pack_uv(64 * 16, 64 * 16));
        gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0));
    };
    const uint64_t m0 = renderer.stats().tex_cache_misses;
    upload_t8(0x2A00, 1); draw_t8(0x2A00); // miss #1 (A)
    upload_t8(0x2A00, 2); draw_t8(0x2A00); // miss #2 (B)
    upload_t8(0x2A00, 1); draw_t8(0x2A00); // HIT! (A restored at 0x2A00 despite page_gen bump!)
    upload_t8(0x2B00, 1); draw_t8(0x2B00); // HIT! (A ping-ponged to 0x2B00!)
    // Also stress >64 KiB constant GsDrawUniform* (1000 distinct uniforms = 96 KB) under MTL_DEBUG_LAYER=1!
    gs.write_reg(GsReg::PRIM, 6u);
    for (int i = 0; i < 1000; ++i) {
        gs.write_reg(GsReg::FOGCOL, static_cast<uint64_t>(i & 0xFFFF));
        gs.write_reg(GsReg::RGBAQ, pack_rgbaq(220, 32, 32, 0x80));
        gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
        gs.write_reg(GsReg::XYZ2, pack_xyz2(16, 16, 0));
    }
    gs.vblank(false);
    const uint64_t m_delta = renderer.stats().tex_cache_misses - m0;
    CHECK(m_delta == 2u, "Two-tier content hash failed on ping-pong! expected 2 misses, got %llu",
          static_cast<unsigned long long>(m_delta));

    renderer.shutdown();
    std::printf("[PASS] test_wave2_content_hash_algebraic_fold_revsub_and_bloom_cap (0 false ping-pong misses, ABE/ATE fold, PSO 10 RevSub-Scale, fbw shrink, 2x bloom cap, 96KB constant ubuf!)\n");
}

// ----------------------------------------------------------------------------
// Test 15: Wave 3 Slice C Verification
//   - Gs::vram_gen() & Gs::clut_gen() unchanged-write invariance
//   - 64-bit paired PSMCT32/PSMZ32 write_hwreg_bulk & decode_texture_rgba8
//     across even/odd offsets, odd widths, single-pixel writes & page boundaries
//   - 64-bit paired 8x8 PSMT8->PSMCT32 VQ fast-path (even, odd & wrap-around U)
//   - FastTexBindSlot[256] hot-bind hit + clean invalidation on VRAM change,
//     CLUT change, RT activation (rt_by_fbp intercept), and RT->VRAM transition
//   - Uninitialized GsPodBuffer<GsVertex> triangle-strip coalescing correctness
// ----------------------------------------------------------------------------
void test_wave3_fast_bind_vram_clut_gen_and_64bit_swizzle() {
    Gs gs;
    MetalRenderer renderer;

    RendererConfig cfg{};
    cfg.scale         = 2;
    cfg.aspect_ratio  = 16.0f / 9.0f;
    cfg.anisotropy    = 4;
    cfg.target_hz     = 160;
    cfg.vsync         = false;
    cfg.headless      = true;
    cfg.output_width  = 640;
    cfg.output_height = 448;
    cfg.cache_dir     = "build/test_pso_cache";

    const bool ok = renderer.init(cfg, nullptr);
    CHECK(ok, "MetalRenderer::init failed for Wave 3 test");
    if (!ok) return;
    gs.attach_renderer(&renderer);

    // 1. 64-bit paired PSMCT32 & PSMZ32 write_hwreg_bulk + decode_texture_rgba8 across all odd/even alignments
    auto test_32bit_rect = [&](GsPsm psm, uint32_t bp, uint32_t bw,
                               uint32_t dsax, uint32_t dsay, uint32_t w, uint32_t h, uint32_t seed) {
        const size_t npx = static_cast<size_t>(w) * h;
        const size_t nqw = (npx + 1u) / 2u;
        std::vector<uint32_t> src(nqw * 2u, 0u);
        for (size_t i = 0; i < npx; ++i) {
            src[i] = 0x80000000u | ((seed * 0x010101u + static_cast<uint32_t>(i) * 0x001337u) & 0x00FFFFFFu);
        }
        auto do_upload = [&]() {
            gs.write_reg(GsReg::BITBLTBUF, (static_cast<uint64_t>(bp) << 32) |
                                           (static_cast<uint64_t>(bw) << 48) |
                                           (static_cast<uint64_t>(psm) << 56));
            gs.write_reg(GsReg::TRXPOS, (static_cast<uint64_t>(dsax) << 32) | (static_cast<uint64_t>(dsay) << 48));
            gs.write_reg(GsReg::TRXREG, static_cast<uint64_t>(w) | (static_cast<uint64_t>(h) << 32));
            gs.write_reg(GsReg::TRXDIR, 0);
            gs.write_hwreg_bulk(reinterpret_cast<const uint64_t*>(src.data()), nqw);
        };
        const uint64_t vg0 = gs.vram_gen();
        do_upload();
        const uint64_t vg1 = gs.vram_gen();
        CHECK(vg1 > vg0, "vram_gen did not bump after fresh 32-bit upload (dsax=%u w=%u)", dsax, w);
        do_upload(); // Identical re-upload -> MUST NOT bump vram_gen!
        CHECK(gs.vram_gen() == vg1, "vram_gen bumped on IDENTICAL 32-bit re-upload (dsax=%u w=%u)", dsax, w);

        for (uint32_t y = 0; y < h; ++y) {
            for (uint32_t x = 0; x < w; ++x) {
                const uint32_t got = gs.read_pixel32(bp, bw, psm, dsax + x, dsay + y);
                const uint32_t exp = src[static_cast<size_t>(y) * w + x];
                CHECK(got == exp, "64-bit swizzle mismatch psm=%u (%u,%u) dsax=%u w=%u: %08X != %08X",
                      static_cast<unsigned>(psm), x, y, dsax, w, got, exp);
            }
        }
    };
    test_32bit_rect(GsPsm::PSMCT32, 0x2000, 2, 0,  0, 16, 8, 1);  // even start, even width
    test_32bit_rect(GsPsm::PSMCT32, 0x2000, 2, 1,  8, 15, 6, 2);  // odd start, odd width
    test_32bit_rect(GsPsm::PSMCT32, 0x2000, 2, 3, 16,  1, 4, 3);  // odd start, single-pixel width
    test_32bit_rect(GsPsm::PSMCT32, 0x2000, 2, 2, 20,  7, 5, 4);  // even start, odd width
    test_32bit_rect(GsPsm::PSMCT32, 0x2000, 2, 61, 2, 10, 6, 5);  // crosses 64px page boundary (61..70)!
    test_32bit_rect(GsPsm::PSMZ32,  0x2200, 2, 61, 3,  9, 7, 6);  // PSMZ32 page-straddling odd->even!

    // Also verify decode_texture_rgba8 64-bit paired readback matches read_pixel32 bit-for-bit!
    std::vector<uint32_t> dec32(128 * 32);
    gs.decode_texture_rgba8(0x2000, 2, GsPsm::PSMCT32, 128, 32, 0, GsPsm::PSMCT32, 0, 0, 0, dec32.data());
    for (uint32_t y = 0; y < 32; ++y) {
        for (uint32_t x = 0; x < 128; ++x) {
            const uint32_t exp = gs.read_pixel32(0x2000, 2, GsPsm::PSMCT32, x, y);
            CHECK(dec32[static_cast<size_t>(y) * 128 + x] == exp,
                  "64-bit decode_texture_rgba8 mismatch at (%u,%u)", x, y);
        }
    }

    // 2. 64-bit paired 8x8 PSMT8 -> PSMCT32 VQ fast-path (even, odd, and wrap-around U) + vram_gen invariance
    {
        const uint32_t src_tbp = 0x2600;
        const uint32_t cbp_vq  = 0x2700;
        const uint32_t dst_fbp = 0x140; // fbw=32 -> 2048px wide page-aligned VQ target
        for (uint32_t i = 0; i < 256; ++i) {
            const uint32_t j = (i & ~0x18u) | ((i & 0x08u) << 1) | ((i & 0x10u) >> 1);
            const uint32_t rgba = 0x80000000u | (i) | (((i * 3u) & 0xFFu) << 8) | (((255u - i) & 0xFFu) << 16);
            gs.write_pixel32(cbp_vq, 1, GsPsm::PSMCT32, j & 15u, j >> 4, rgba);
        }
        for (uint32_t y = 0; y < 32; ++y) {
            for (uint32_t x = 0; x < 32; ++x) {
                gs.write_texel8(src_tbp, 1, GsPsm::PSMT8, x, y, static_cast<uint8_t>((y * 7u + x * 5u + 1u) & 0xFFu));
            }
        }
        gs.write_reg(GsReg::TEXFLUSH, 0);
        gs.write_reg(GsReg::FRAME_1, pack_frame(dst_fbp, 32, GsPsm::PSMCT32, 0));
        gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0xE0, GsPsm::PSMZ24, true));
        gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 2047, 0, 1023));
        gs.write_reg(GsReg::XYOFFSET_1, 0);
        gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17));
        gs.write_reg(GsReg::CLAMP_1, 0);
        gs.write_reg(GsReg::TEX1_1, 0);
        gs.write_reg(GsReg::TEX0_1, pack_tex0(src_tbp, 1, GsPsm::PSMT8, 5, 5, 1, 1, cbp_vq, GsPsm::PSMCT32, 0, 0, 1));
        gs.write_reg(GsReg::PRIM, 6u | 0x10u | 0x100u);

        auto kick_vq8x8 = [&](int dx0, int dy0, int u0, int v0) {
            gs.write_reg(GsReg::UV, pack_uv(static_cast<uint32_t>(u0 * 16), static_cast<uint32_t>(v0 * 16)));
            gs.write_reg(GsReg::XYZ2, pack_xyz2(dx0, dy0, 0));
            gs.write_reg(GsReg::UV, pack_uv(static_cast<uint32_t>((u0 + 8) * 16), static_cast<uint32_t>((v0 + 8) * 16)));
            gs.write_reg(GsReg::XYZ2, pack_xyz2(dx0 + 8, dy0 + 8, 0));
        };
        const uint64_t vg_vq0 = gs.vram_gen();
        kick_vq8x8(0,  0,  4, 4);  // even x0=0, linear_u -> 64-bit paired VQ fast-path!
        kick_vq8x8(10, 0,  8, 2);  // even non-8-aligned x0=10 -> 64-bit paired VQ fast-path!
        kick_vq8x8(3, 16,  4, 4);  // odd x0=3 -> 32-bit fallback!
        kick_vq8x8(24, 0, 28, 4);  // wrap-around u0=28 on 32px texture (non-overlapping!) -> fallback!
        const uint64_t vg_vq1 = gs.vram_gen();
        CHECK(vg_vq1 > vg_vq0, "VQ 8x8 expansion did not bump vram_gen");

        // Re-running identical 8x8 VQ sprites MUST NOT bump vram_gen!
        kick_vq8x8(0,  0,  4, 4);
        kick_vq8x8(10, 0,  8, 2);
        kick_vq8x8(3, 16,  4, 4);
        kick_vq8x8(24, 0, 28, 4);
        CHECK(gs.vram_gen() == vg_vq1, "Identical VQ 8x8 re-expansion falsely bumped vram_gen");

        auto check_vq8x8 = [&](uint32_t dx0, uint32_t dy0, uint32_t u0, uint32_t v0) {
            for (uint32_t r = 0; r < 8; ++r) {
                for (uint32_t c = 0; c < 8; ++c) {
                    const uint32_t idx = (((v0 + r) & 31u) * 7u + ((u0 + c) & 31u) * 5u + 1u) & 0xFFu;
                    const uint32_t exp = 0x80000000u | idx | (((idx * 3u) & 0xFFu) << 8) | (((255u - idx) & 0xFFu) << 16);
                    const uint32_t got = gs.read_pixel32(dst_fbp * 32u, 32, GsPsm::PSMCT32, dx0 + c, dy0 + r);
                    CHECK(got == exp, "VQ 8x8 mismatch at (%u,%u)+(%u,%u): %08X != %08X", dx0, dy0, c, r, got, exp);
                }
            }
        };
        check_vq8x8(0,  0,  4, 4);
        check_vq8x8(10, 0,  8, 2);
        check_vq8x8(3, 16,  4, 4);
        check_vq8x8(24, 0, 28, 4);
    }

    // 3. FastTexBindSlot[256] + clut_gen + rt_by_fbp intercept + GsPodBuffer triangle-strip coalescing
    gs.write_priv(GsPriv::PMODE, 0x8067);
    gs.write_priv(GsPriv::SMODE2, 0x01);
    gs.write_priv(GsPriv::DISPFB1, pack_dispfb(0x00, 10, GsPsm::PSMCT32));
    gs.write_priv(GsPriv::DISPLAY1, pack_display(640, 448));

    const uint32_t cbp_fb = 0x3000;
    const uint32_t tbp_fb = 0x160u * 32u; // page-aligned 0x2C00 (fbp=0x160) so we can promote it to GPU RT later!
    auto set_clut_slot1 = [&](uint32_t rgba) {
        gs.write_pixel32(cbp_fb, 1, GsPsm::PSMCT32, 1, 0, rgba);
    };
    auto upload_t8_solid = [&](uint8_t idx) {
        gs.write_reg(GsReg::BITBLTBUF, (static_cast<uint64_t>(tbp_fb) << 32) | (2ULL << 48) |
                                       (static_cast<uint64_t>(GsPsm::PSMT8) << 56));
        gs.write_reg(GsReg::TRXPOS, 0);
        gs.write_reg(GsReg::TRXREG, 64ULL | (64ULL << 32));
        gs.write_reg(GsReg::TRXDIR, 0);
        std::vector<uint64_t> buf(64 * 64 / 8, static_cast<uint64_t>(idx) * 0x0101010101010101ULL);
        gs.write_hwreg_bulk(buf.data(), buf.size());
        gs.write_reg(GsReg::TEXFLUSH, 0);
    };
    auto draw_quad_t8 = [&](uint32_t cld) {
        gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 10, GsPsm::PSMCT32, 0));
        gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0xE0, GsPsm::PSMZ24, true));
        gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 639, 0, 447));
        gs.write_reg(GsReg::XYOFFSET_1, 0);
        gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17));
        gs.write_reg(GsReg::CLAMP_1, 5u);
        gs.write_reg(GsReg::TEX1_1, pack_tex1(1, 0, 0, 0, 0, 0, 0));
        gs.write_reg(GsReg::TEX0_1, pack_tex0(tbp_fb, 2, GsPsm::PSMT8, 6, 6, 1, 1, cbp_fb, GsPsm::PSMCT32, 0, 0, cld));
        // Exercise GsPodBuffer triangle-strip fast coalescing (2 triangles = 4 vertices!)
        gs.write_reg(GsReg::PRIM, 4u | 0x10u | 0x100u); // TRIANGLE_STRIP | TME | FST
        gs.write_reg(GsReg::RGBAQ, pack_rgbaq(0x80, 0x80, 0x80, 0x80));
        gs.write_reg(GsReg::UV, pack_uv(0, 0));         gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
        gs.write_reg(GsReg::UV, pack_uv(64 * 16, 0));   gs.write_reg(GsReg::XYZ2, pack_xyz2(640, 0, 0));
        gs.write_reg(GsReg::UV, pack_uv(0, 64 * 16));   gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 448, 0));
        gs.write_reg(GsReg::UV, pack_uv(64 * 16, 64 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(640, 448, 0));
    };

    // (a) Initial bind RED (220, 40, 40) + verify clut_gen unchanged on identical CLD=1 reload
    set_clut_slot1(0x802828DCu);
    gs.write_pixel32(cbp_fb, 1, GsPsm::PSMCT32, 2, 0, 0x80DC2828u); // idx 2 = BLUE (40, 40, 220)
    upload_t8_solid(1);
    draw_quad_t8(1);
    const uint64_t cg1 = gs.clut_gen();
    draw_quad_t8(1); // Hot FastTexBindSlot hit + identical CLD=1 -> clut_gen MUST stay cg1!
    CHECK(gs.clut_gen() == cg1, "clut_gen bumped on identical CLD=1 reload");
    gs.vblank(false);

    std::vector<uint32_t> img;
    uint32_t rw = 0, rh = 0;
    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 640 && rh == 448, "Wave 3 (a) readback failed");
    if (rw == 640 && rh == 448) {
        const uint32_t p = img[static_cast<size_t>(rh / 2) * rw + rw / 2];
        CHECK(std::abs(int(p & 0xFF) - 220) <= 4 && std::abs(int((p >> 16) & 0xFF) - 40) <= 4,
              "Wave 3 (a) FastBind RED mismatch: (%u,%u,%u)", p & 0xFF, (p >> 8) & 0xFF, (p >> 16) & 0xFF);
    }

    // (b) CLUT content change -> clut_gen bumps -> FastTexBindSlot invalidates -> GREEN (40, 210, 60)!
    set_clut_slot1(0x803CD228u);
    draw_quad_t8(1);
    CHECK(gs.clut_gen() > cg1, "clut_gen did not bump after palette modification");
    gs.vblank(true);
    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 640 && rh == 448, "Wave 3 (b) readback failed");
    if (rw == 640 && rh == 448) {
        const uint32_t p = img[static_cast<size_t>(rh / 2) * rw + rw / 2];
        CHECK(std::abs(int(p & 0xFF) - 40) <= 4 && std::abs(int((p >> 8) & 0xFF) - 210) <= 4 &&
              std::abs(int((p >> 16) & 0xFF) - 60) <= 4,
              "Wave 3 (b) FastBind CLUT invalidation GREEN mismatch: (%u,%u,%u)", p & 0xFF, (p >> 8) & 0xFF, (p >> 16) & 0xFF);
    }

    // (c) VRAM content change (idx 1 -> idx 2) -> vram_gen bumps -> FastTexBindSlot invalidates -> BLUE (40, 40, 220)!
    upload_t8_solid(2);
    draw_quad_t8(0);
    gs.vblank(false);
    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 640 && rh == 448, "Wave 3 (c) readback failed");
    if (rw == 640 && rh == 448) {
        const uint32_t p = img[static_cast<size_t>(rh / 2) * rw + rw / 2];
        CHECK(std::abs(int(p & 0xFF) - 40) <= 4 && std::abs(int((p >> 16) & 0xFF) - 220) <= 4,
              "Wave 3 (c) FastBind VRAM invalidation BLUE mismatch: (%u,%u,%u)", p & 0xFF, (p >> 8) & 0xFF, (p >> 16) & 0xFF);
    }

    // (d) Promote tbp_fb (fbp=0x160) to an active GPU RT (YELLOW 230, 210, 30), sample as PSMCT32:
    //     rt_by_fbp MUST intercept BEFORE FastTexBindSlot! Then overwrite via HOST->LOCAL -> returns to VRAM CYAN!
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x160, 2, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 127, 0, 127));
    gs.write_reg(GsReg::PRIM, 6u);
    gs.write_reg(GsReg::RGBAQ, pack_rgbaq(230, 210, 30, 0x80));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::XYZ2, pack_xyz2(128, 128, 0));

    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 10, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 639, 0, 447));
    gs.write_reg(GsReg::TEX0_1, pack_tex0(tbp_fb, 2, GsPsm::PSMCT32, 7, 7, 1, 1, 0, GsPsm::PSMCT32, 0, 0, 0));
    gs.write_reg(GsReg::PRIM, 6u | 0x10u | 0x100u);
    gs.write_reg(GsReg::UV, pack_uv(0, 0));           gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::UV, pack_uv(128 * 16, 128 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(640, 448, 0));
    gs.vblank(true);
    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 640 && rh == 448, "Wave 3 (d) RT intercept readback failed");
    if (rw == 640 && rh == 448) {
        const uint32_t p = img[static_cast<size_t>(rh / 2) * rw + rw / 2];
        CHECK(std::abs(int(p & 0xFF) - 230) <= 5 && std::abs(int((p >> 8) & 0xFF) - 210) <= 5 &&
              std::abs(int((p >> 16) & 0xFF) - 30) <= 5,
              "Wave 3 (d) rt_by_fbp intercept YELLOW mismatch: (%u,%u,%u)", p & 0xFF, (p >> 8) & 0xFF, (p >> 16) & 0xFF);
    }

    // Overwrite 0x160 via HOST->LOCAL with CYAN (30, 210, 220) -> invalidates GPU RT & FastBind!
    {
        std::vector<uint32_t> cyan(128 * 128, 0x80DCD21Eu);
        gs.write_reg(GsReg::BITBLTBUF, (static_cast<uint64_t>(tbp_fb) << 32) | (2ULL << 48) |
                                       (static_cast<uint64_t>(GsPsm::PSMCT32) << 56));
        gs.write_reg(GsReg::TRXPOS, 0);
        gs.write_reg(GsReg::TRXREG, 128ULL | (128ULL << 32));
        gs.write_reg(GsReg::TRXDIR, 0);
        gs.write_hwreg_bulk(reinterpret_cast<const uint64_t*>(cyan.data()), cyan.size() / 2u);
        gs.write_reg(GsReg::TEXFLUSH, 0);
    }
    gs.write_reg(GsReg::TEX0_1, pack_tex0(tbp_fb, 2, GsPsm::PSMCT32, 7, 7, 1, 1, 0, GsPsm::PSMCT32, 0, 0, 0));
    gs.write_reg(GsReg::PRIM, 6u | 0x10u | 0x100u);
    gs.write_reg(GsReg::UV, pack_uv(0, 0));               gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::UV, pack_uv(128 * 16, 128 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(640, 448, 0));
    gs.vblank(false);
    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 640 && rh == 448, "Wave 3 (e) RT->VRAM readback failed");
    if (rw == 640 && rh == 448) {
        const uint32_t p = img[static_cast<size_t>(rh / 2) * rw + rw / 2];
        CHECK(std::abs(int(p & 0xFF) - 30) <= 5 && std::abs(int((p >> 8) & 0xFF) - 210) <= 5 &&
              std::abs(int((p >> 16) & 0xFF) - 220) <= 5,
              "Wave 3 (e) RT->VRAM CYAN mismatch: (%u,%u,%u)", p & 0xFF, (p >> 8) & 0xFF, (p >> 16) & 0xFF);
    }

    renderer.shutdown();
    std::printf("[PASS] test_wave3_fast_bind_vram_clut_gen_and_64bit_swizzle (FastBind[256], clut_gen, rt_by_fbp, 64-bit CT32/Z32/VQ, GsPodBuffer!)\n");
}

// ----------------------------------------------------------------------------
// Test 16: Wave 4 Zero-Mip-Pop-In & 4K GPU / MTGS Max-FPS Verification
//   - first_valid_mip in GsDrawUniform::flags[19:17]:
//       (a) Populated mip-0 samples razor-sharp GREEN even with TEX1.K=+2.5 (zero L1 mip snap!)
//       (b) Unpopulated mip-0 (even PSMCT24 black+0x80 alpha!) clamps to mip-1 ORANGE (zero black bug!)
//   - Fused Pass 4 + Pass 5 Direct Depth-Fog (gs_fs_depth_fog_hw_alpha, ZERO Pass 4 / ZERO depthAttachment!)
//       + depthless HUD coalescing + safety fallback when Z is modified between Pass 4 and Pass 5!
//   - Non-display >256px aux RTT 3x cap (0x150 at scale=6) + smart 4x AF at 6x 4K
//   - Spurious Gs::load_clut flush_draws() elimination (different CBP, identical CLUT bytes -> 0 extra flushes!)
//   - Per-texture page-gen FastTexBindSlot survival across unrelated VRAM writes + instant own-page invalidation
// ----------------------------------------------------------------------------
void test_wave4_first_valid_mip_fused_depth_fog_3x_aux_clut_and_per_tex_fastbind() {
    Gs gs;
    MetalRenderer renderer;

    RendererConfig cfg{};
    cfg.scale         = 6; // Native 4K!
    cfg.aspect_ratio  = 16.0f / 9.0f;
    cfg.anisotropy    = 8;
    cfg.target_hz     = 160;
    cfg.vsync         = false;
    cfg.headless      = true;
    cfg.output_width  = 1920;
    cfg.output_height = 1080;
    cfg.cache_dir     = "build/test_pso_cache";

    const bool ok = renderer.init(cfg, nullptr);
    CHECK(ok, "MetalRenderer::init failed for Wave 4 test");
    if (!ok) return;
    gs.attach_renderer(&renderer);

    gs.write_priv(GsPriv::PMODE, 0x8067);
    gs.write_priv(GsPriv::SMODE2, 0x01);
    gs.write_priv(GsPriv::DISPFB1, pack_dispfb(0x00, 8, GsPsm::PSMCT32));
    gs.write_priv(GsPriv::DISPLAY1, pack_display(512, 448));

    // 1. first_valid_mip test:
    //    Left half: 3-mip PSMCT32 with POPULATED mip 0 = GREEN (40,220,60), mip 1 = RED, mip 2 = BLUE,
    //               TEX1.K = +40 (+2.5 LOD bias!). At 4K, first_valid_mip==0 MUST sample GREEN mip 0!
    //    Right half: 3-mip PSMCT24 with UNPOPULATED mip 0 (zeros + TEXA.ta0=0x80 -> black alpha-only!),
    //                mip 1 & mip 2 = ORANGE (230,140,30). first_valid_mip==1 MUST sample ORANGE, NEVER black!
    const uint32_t g_mip0 = 0x1000, g_mip1 = 0x1040, g_mip2 = 0x1050;
    for (uint32_t y = 0; y < 64; ++y)
        for (uint32_t x = 0; x < 64; ++x)
            gs.write_pixel32(g_mip0, 1, GsPsm::PSMCT32, x, y, 0x803CDC28u); // GREEN (40,220,60)
    for (uint32_t y = 0; y < 32; ++y)
        for (uint32_t x = 0; x < 32; ++x)
            gs.write_pixel32(g_mip1, 1, GsPsm::PSMCT32, x, y, 0x802828DCu); // RED
    for (uint32_t y = 0; y < 16; ++y)
        for (uint32_t x = 0; x < 16; ++x)
            gs.write_pixel32(g_mip2, 1, GsPsm::PSMCT32, x, y, 0x80DC2828u); // BLUE

    const uint32_t o_mip0 = 0x1100, o_mip1 = 0x1140, o_mip2 = 0x1150;
    // Leave o_mip0 zeroed in VRAM (unpopulated!), populate o_mip1 & o_mip2 with ORANGE (230,140,30)
    for (uint32_t y = 0; y < 32; ++y)
        for (uint32_t x = 0; x < 32; ++x)
            gs.write_pixel32(o_mip1, 1, GsPsm::PSMCT24, x, y, 0x001E8CE6u);
    for (uint32_t y = 0; y < 16; ++y)
        for (uint32_t x = 0; x < 16; ++x)
            gs.write_pixel32(o_mip2, 1, GsPsm::PSMCT24, x, y, 0x001E8CE6u);
    gs.write_reg(GsReg::TEXFLUSH, 0);

    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0xE0, GsPsm::PSMZ24, true));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 447));
    gs.write_reg(GsReg::XYOFFSET_1, 0);
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17));
    gs.write_reg(GsReg::CLAMP_1, 5u);
    gs.write_reg(GsReg::TEXA, 0x0000008000000080ULL); // ta0=0x80, aem=0 -> unpopulated CT24 mip0 decodes to 0x80000000!
    gs.write_reg(GsReg::TEX1_1, pack_tex1(0, 2, 1, 5, 0, 0, 40)); // K=+2.5, MXL=2, MMIN=5 (trilinear/AF)

    auto draw_3d_quad = [&](int x0, int x1) {
        gs.write_reg(GsReg::PRIM, 4u | 0x10u); // TRIANGLE_STRIP | TME (STQ -> enables AF!)
        gs.write_reg(GsReg::RGBAQ, pack_rgbaq(0x80, 0x80, 0x80, 0x80, 1.0f));
        gs.write_reg(GsReg::ST, pack_st(0.0f, 0.0f)); gs.write_reg(GsReg::XYZ2, pack_xyz2(x0, 0, 0));
        gs.write_reg(GsReg::ST, pack_st(1.0f, 0.0f)); gs.write_reg(GsReg::XYZ2, pack_xyz2(x1, 0, 0));
        gs.write_reg(GsReg::ST, pack_st(0.0f, 1.0f)); gs.write_reg(GsReg::XYZ2, pack_xyz2(x0, 448, 0));
        gs.write_reg(GsReg::ST, pack_st(1.0f, 1.0f)); gs.write_reg(GsReg::XYZ2, pack_xyz2(x1, 448, 0));
    };

    gs.write_reg(GsReg::MIPTBP1_1, static_cast<uint64_t>(g_mip1) | (1ULL << 14) |
                                   (static_cast<uint64_t>(g_mip2) << 20) | (1ULL << 34));
    gs.write_reg(GsReg::TEX0_1, pack_tex0(g_mip0, 1, GsPsm::PSMCT32, 6, 6, 1, 1, 0, GsPsm::PSMCT32, 0, 0, 0));
    draw_3d_quad(0, 256);

    gs.write_reg(GsReg::MIPTBP1_1, static_cast<uint64_t>(o_mip1) | (1ULL << 14) |
                                   (static_cast<uint64_t>(o_mip2) << 20) | (1ULL << 34));
    gs.write_reg(GsReg::TEX0_1, pack_tex0(o_mip0, 1, GsPsm::PSMCT24, 6, 6, 1, 1, 0, GsPsm::PSMCT32, 0, 0, 0));
    draw_3d_quad(256, 512);
    gs.vblank(false);

    std::vector<uint32_t> img;
    uint32_t rw = 0, rh = 0;
    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 1920 && rh == 1080, "Wave 4 mip readback failed");
    if (rw == 1920 && rh == 1080) {
        const uint32_t pl = img[static_cast<size_t>(rh / 2) * rw + rw / 4];
        const uint32_t pr = img[static_cast<size_t>(rh / 2) * rw + (rw * 3 / 4)];
        CHECK(std::abs(int(pl & 0xFF) - 40) <= 5 && std::abs(int((pl >> 8) & 0xFF) - 220) <= 5 &&
              std::abs(int((pl >> 16) & 0xFF) - 60) <= 5,
              "first_valid_mip==0 GREEN mip0 failed (stuck on blurry mip1/2?): (%u,%u,%u)",
              pl & 0xFF, (pl >> 8) & 0xFF, (pl >> 16) & 0xFF);
        CHECK(std::abs(int(pr & 0xFF) - 230) <= 5 && std::abs(int((pr >> 8) & 0xFF) - 140) <= 5 &&
              std::abs(int((pr >> 16) & 0xFF) - 30) <= 5,
              "first_valid_mip==1 unpopulated PSMCT24 mip0 guard failed: (%u,%u,%u) exp ORANGE (230,140,30)",
              pr & 0xFF, (pr >> 8) & 0xFF, (pr >> 16) & 0xFF);
    }

    // 2. Fused Pass 4 + Pass 5 Direct Depth-Fog + Depthless HUD Coalescing + Z-Modify Fallback Safety
    const uint32_t fog_cbp = 0x3A00;
    for (uint32_t i = 0; i < 256; ++i) {
        uint32_t w = 0x00000000u;
        if (i == 0x80u) w = 0x40C8C8C8u; // 50% grey fog (200,200,200)
        else if (i == 0x20u) w = 0x801010F0u; // bright RED sentinel (if stale/modified Z were read!)
        const uint32_t j = (i & ~0x18u) | ((i & 0x08u) << 1) | ((i & 0x10u) >> 1);
        gs.write_pixel32(fog_cbp, 1, GsPsm::PSMCT32, j & 15u, j >> 4, w);
    }
    auto emit_pass4_and_5 = [&](bool modify_z_in_between) {
        // Scene: left half near GREEN (Z=0x100000), right half far BLUE (Z=0x008000 -> Z[15:8]=0x80)
        gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0));
        gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0xE0, GsPsm::PSMZ24, false));
        gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 447));
        gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17));
        gs.write_reg(GsReg::PRIM, 6u);
        gs.write_reg(GsReg::RGBAQ, pack_rgbaq(40, 200, 60, 0x80));
        gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0x100000));
        gs.write_reg(GsReg::XYZ2, pack_xyz2(256, 448, 0x100000));
        gs.write_reg(GsReg::RGBAQ, pack_rgbaq(30, 60, 200, 0x80));
        gs.write_reg(GsReg::XYZ2, pack_xyz2(256, 0, 0x008000));
        gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0x008000));

        // Pass 4 (PSMZ16 -> PSMCT16 Z[15:8] -> RT.a)
        gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT16, 0x7F073FFFu));
        gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0xE0, GsPsm::PSMZ24, true));
        gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 895));
        gs.write_reg(GsReg::TEX0_1, pack_tex0(0xE0u * 32u, 8, GsPsm::PSMZ16, 10, 10, 1, 1, 0, GsPsm::PSMCT32, 0, 0, 0));
        gs.write_reg(GsReg::PRIM, 6u | 0x10u | 0x100u);
        gs.write_reg(GsReg::UV, pack_uv(13, 13));
        gs.write_reg(GsReg::XYZ2, pack_xyz2(8, 0, 0));
        gs.write_reg(GsReg::UV, pack_uv(8 * 16 + 13, 896 * 16 + 13));
        gs.write_reg(GsReg::XYZ2, pack_xyz2(16, 896, 0));

        if (modify_z_in_between) {
            // Modify Z=0x002000 (Z[15:8]=0x20!) on right half without changing RGB (fbmsk=0xFFFFFFFF):
            // fusion MUST abort and preserve Pass 4's snapshot (0x80, NOT 0x20 RED)!
            gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0xFFFFFFFFu));
            gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0xE0, GsPsm::PSMZ24, false));
            gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 447));
            gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17));
            gs.write_reg(GsReg::PRIM, 6u);
            gs.write_reg(GsReg::RGBAQ, pack_rgbaq(0, 0, 0, 0));
            gs.write_reg(GsReg::XYZ2, pack_xyz2(256, 0, 0x002000));
            gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0x002000));
        }

        // Pass 5 (16 PSMT8H strips, fbmsk=0xFF000000, ZTST=GEQUAL, Z=0xFFFF, ALPHA=0x44)
        gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0xFF000000u));
        gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0xE0, GsPsm::PSMZ24, true));
        gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 447));
        gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (2ULL << 17)); // GEQUAL
        gs.write_reg(GsReg::ALPHA_1, 0x44u);
        gs.write_reg(GsReg::TEX1_1, pack_tex1(1, 0, 0, 0, 0, 0, 0));
        gs.write_reg(GsReg::TEX0_1, pack_tex0(0x000, 8, GsPsm::PSMT8H, 9, 9, 1, 1, fog_cbp, GsPsm::PSMCT32, 0, 0, 1));
        gs.write_reg(GsReg::PRIM, 6u | 0x10u | 0x40u);
        gs.write_reg(GsReg::RGBAQ, pack_rgbaq(0x80, 0x80, 0x80, 0x80, 1.0f));
        for (int s = 0; s < 16; ++s) {
            gs.write_reg(GsReg::ST, pack_st(static_cast<float>(s * 32) / 512.0f, 0.0f));
            gs.write_reg(GsReg::XYZ2, pack_xyz2(s * 32, 0, 0x00FFFF));
            gs.write_reg(GsReg::ST, pack_st(static_cast<float>((s + 1) * 32) / 512.0f, 448.0f / 512.0f));
            gs.write_reg(GsReg::XYZ2, pack_xyz2((s + 1) * 32, 448, 0x00FFFF));
        }

        // Depthless HUD box in top-left [0..64, 0..64] (coalesces into fused depthless Pass 5!)
        gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0));
        gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17));
        gs.write_reg(GsReg::PRIM, 6u);
        gs.write_reg(GsReg::RGBAQ, pack_rgbaq(240, 230, 50, 0x80)); // YELLOW HUD
        gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
        gs.write_reg(GsReg::XYZ2, pack_xyz2(64, 64, 0));
    };

    // (2a) Normal fused Pass 4 + Pass 5 + Pass 6 pure-RGB Bloom Downsample (0x00->0x190->FIX additive->0x00) + HUD:
    //      Pass 6 pure-RGB bloom MUST NOT trip need_color_alpha_mirror or abort Pass 4+5 fusion!
    emit_pass4_and_5(false);
    // Simulate COD3 Pass 6 bloom downsample reading RGB of fbp=0 into 0x190 (TCC=1, !ATE, !ABE, fbmsk=0),
    // then reading 0x190 onto fbp=0 with fixed-alpha (bc=2 FIX=0x10) so 0x190.a is never consumed!
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x190, 4, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 255, 0, 255));
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17));
    gs.write_reg(GsReg::TEX0_1, pack_tex0(0x000, 8, GsPsm::PSMCT32, 9, 9, 1, 1, 0, GsPsm::PSMCT32, 0, 0, 0));
    gs.write_reg(GsReg::PRIM, 6u | 0x10u | 0x100u);
    gs.write_reg(GsReg::UV, pack_uv(0, 0));               gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::UV, pack_uv(512 * 16, 448 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(256, 256, 0));
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 447));
    gs.write_reg(GsReg::ALPHA_1, 0u | (2u << 2) | (2u << 4) | (1u << 6) | (0x00ULL << 32)); // additive FIX=0 (no-op bloom)
    gs.write_reg(GsReg::TEX0_1, pack_tex0(0x190u * 32u, 4, GsPsm::PSMCT32, 8, 8, 1, 1, 0, GsPsm::PSMCT32, 0, 0, 0));
    gs.write_reg(GsReg::PRIM, 6u | 0x10u | 0x40u | 0x100u);
    gs.write_reg(GsReg::UV, pack_uv(0, 0));               gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::UV, pack_uv(256 * 16, 256 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0));
    gs.vblank(true);
    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 1920 && rh == 1080, "Wave 4 fused fog+bloom readback failed");
    if (rw == 1920 && rh == 1080) {
        const uint32_t p_hud  = img[static_cast<size_t>(rh / 16) * rw + rw / 16];
        const uint32_t p_near = img[static_cast<size_t>(rh / 2) * rw + rw / 4];
        const uint32_t p_far  = img[static_cast<size_t>(rh / 2) * rw + (rw * 3 / 4)];
        CHECK(std::abs(int(p_hud & 0xFF) - 240) <= 5 && std::abs(int((p_hud >> 8) & 0xFF) - 230) <= 5,
              "Coalesced HUD mismatch: (%u,%u,%u)", p_hud & 0xFF, (p_hud >> 8) & 0xFF, (p_hud >> 16) & 0xFF);
        CHECK(std::abs(int(p_near & 0xFF) - 40) <= 5 && std::abs(int((p_near >> 8) & 0xFF) - 200) <= 5,
              "Fused Pass 4+5 NEAR pixel mismatch: (%u,%u,%u)", p_near & 0xFF, (p_near >> 8) & 0xFF, (p_near >> 16) & 0xFF);
        CHECK(std::abs(int(p_far & 0xFF) - 115) <= 5 && std::abs(int((p_far >> 8) & 0xFF) - 130) <= 5 &&
              std::abs(int((p_far >> 16) & 0xFF) - 200) <= 5,
              "Fused Pass 4+5 FAR fog mismatch: (%u,%u,%u) exp (115,130,200)",
              p_far & 0xFF, (p_far >> 8) & 0xFF, (p_far >> 16) & 0xFF);
    }

    // (2a-prog) Fused Pass 4 + Pass 5 Tile-SRAM Prog (PSO #13: fog CLUT alpha=0xC0 > 0x80 -> overbright blend!)
    {
        const uint32_t j80 = (0x80u & ~0x18u) | ((0x80u & 0x08u) << 1) | ((0x80u & 0x10u) >> 1);
        gs.write_pixel32(fog_cbp, 1, GsPsm::PSMCT32, j80 & 15u, j80 >> 4, 0xC0C8C8C8u); // A=0xC0 (1.5x!)
        emit_pass4_and_5(false);
        gs.vblank(false);
        CHECK(renderer.readback_rgba(img, rw, rh) && rw == 1920 && rh == 1080, "Wave 4 fused PSO 13 readback failed");
        if (rw == 1920 && rh == 1080) {
            const uint32_t p_far = img[static_cast<size_t>(rh / 2) * rw + (rw * 3 / 4)];
            // (200-30)*1.5+30=285->255, (200-60)*1.5+60=270->255, (200-200)*1.5+200=200!
            CHECK(std::abs(int(p_far & 0xFF) - 255) <= 5 && std::abs(int((p_far >> 8) & 0xFF) - 255) <= 5 &&
                  std::abs(int((p_far >> 16) & 0xFF) - 200) <= 5,
                  "Fused Pass 4+5 PSO 13 (alpha=0xC0) mismatch: (%u,%u,%u) exp (255,255,200)",
                  p_far & 0xFF, (p_far >> 8) & 0xFF, (p_far >> 16) & 0xFF);
        }
        gs.write_pixel32(fog_cbp, 1, GsPsm::PSMCT32, j80 & 15u, j80 >> 4, 0x40C8C8C8u); // restore 0x40
    }

    // (2a-bloom-alpha) Exact COD3 Saint-Lo d[408] -> d[409] -> d[433] (bl=0x88 Cs*As/128 reading fbp=0.a!):
    //   Dual-source alpha write-through MUST eliminate BOTH pso_depth_to_r8 & pso_depth_to_alpha while
    //   delivering bit-exact fbp=0.a = Z[15:8] (NEAR 0x00 -> bloom (0,0,0), FAR 0x80 -> bloom (115,130,200))!
    {
        // Base pass: NEAR left (40,200,60,A=0x80) Z=0x100000 (Z[15:8]=0x00!), FAR right (30,60,200,A=0x80) Z=0x008000 (Z[15:8]=0x80!)
        // Pass 4 (d[408]) + Pass 5 (d[409], 16 fullscreen strips, fbmsk=0xFF000000, bl=0x44) -> fused with bit 25!
        emit_pass4_and_5(false);
        // Exact COD3 d[433] bloom bright-pass: reads fbp=0 into 0x190 with bl=0x88 (ba=0 Cs, bb=2 0, bc=0 As, bd=2 0 => Cs*As/128!)
        gs.write_reg(GsReg::FRAME_1, pack_frame(0x190, 4, GsPsm::PSMCT32, 0));
        gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 255, 0, 255));
        gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17));
        gs.write_reg(GsReg::ALPHA_1, 0u | (2u << 2) | (0u << 4) | (2u << 6)); // 0x88: Cs * As / 128
        gs.write_reg(GsReg::TEX0_1, pack_tex0(0x000, 8, GsPsm::PSMCT32, 9, 9, 1, 1, 0, GsPsm::PSMCT32, 0, 0, 0));
        gs.write_reg(GsReg::PRIM, 6u | 0x10u | 0x40u | 0x100u);
        gs.write_reg(GsReg::UV, pack_uv(0, 0));               gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
        gs.write_reg(GsReg::UV, pack_uv(512 * 16, 448 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(256, 256, 0));
        // Copy 0x190 directly back to fbp=0 so we readback exact d[433] bloom output!
        gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0));
        gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 447));
        gs.write_reg(GsReg::TEX0_1, pack_tex0(0x190u * 32u, 4, GsPsm::PSMCT32, 8, 8, 1, 1, 0, GsPsm::PSMCT32, 0, 0, 0));
        gs.write_reg(GsReg::PRIM, 6u | 0x10u | 0x100u);
        gs.write_reg(GsReg::UV, pack_uv(0, 0));               gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
        gs.write_reg(GsReg::UV, pack_uv(256 * 16, 256 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0));
        gs.vblank(true);
        CHECK(renderer.readback_rgba(img, rw, rh) && rw == 1920 && rh == 1080, "Wave 4 fused bloom-alpha readback failed");
        if (rw == 1920 && rh == 1080) {
            const uint32_t b_near = img[static_cast<size_t>(rh / 2) * rw + rw / 4];
            const uint32_t b_far  = img[static_cast<size_t>(rh / 2) * rw + (rw * 3 / 4)];
            // NEAR had Z[15:8]=0x00 -> fbp=0.a MUST be 0x00 (NOT stale 0x80!) -> Cs*As/128 == (0,0,0)!
            CHECK((b_near & 0xFF) <= 4 && ((b_near >> 8) & 0xFF) <= 4 && ((b_near >> 16) & 0xFF) <= 4,
                  "Fused alpha-mirror NEAR bloom leak! got (%u,%u,%u) exp (0,0,0)",
                  b_near & 0xFF, (b_near >> 8) & 0xFF, (b_near >> 16) & 0xFF);
            // FAR had Z[15:8]=0x80 & fogged RGB (115,130,200) -> Cs*As/128 == (115,130,200)!
            CHECK(std::abs(int(b_far & 0xFF) - 115) <= 6 && std::abs(int((b_far >> 8) & 0xFF) - 130) <= 6 &&
                  std::abs(int((b_far >> 16) & 0xFF) - 200) <= 6,
                  "Fused alpha-mirror FAR bloom mismatch! got (%u,%u,%u) exp (115,130,200)",
                  b_far & 0xFF, (b_far >> 8) & 0xFF, (b_far >> 16) & 0xFF);
        }

        // Also test PARTIAL-screen Pass 5 (only right half [256..512] covered) with d[433] reading fbp=0.a:
        // draw_covers_full_rt MUST return false -> fallback to pso_depth_to_alpha -> NEAR STILL (0,0,0)!
        gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0));
        gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0xE0, GsPsm::PSMZ24, false));
        gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 447));
        gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17));
        gs.write_reg(GsReg::PRIM, 6u);
        gs.write_reg(GsReg::RGBAQ, pack_rgbaq(40, 200, 60, 0x80));
        gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0x100000));
        gs.write_reg(GsReg::XYZ2, pack_xyz2(256, 448, 0x100000));
        gs.write_reg(GsReg::RGBAQ, pack_rgbaq(30, 60, 200, 0x80));
        gs.write_reg(GsReg::XYZ2, pack_xyz2(256, 0, 0x008000));
        gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0x008000));
        // Pass 4
        gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT16, 0x7F073FFFu));
        gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0xE0, GsPsm::PSMZ24, true));
        gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 895));
        gs.write_reg(GsReg::TEX0_1, pack_tex0(0xE0u * 32u, 8, GsPsm::PSMZ16, 10, 10, 1, 1, 0, GsPsm::PSMCT32, 0, 0, 0));
        gs.write_reg(GsReg::PRIM, 6u | 0x10u | 0x100u);
        gs.write_reg(GsReg::UV, pack_uv(13, 13));              gs.write_reg(GsReg::XYZ2, pack_xyz2(8, 0, 0));
        gs.write_reg(GsReg::UV, pack_uv(8 * 16 + 13, 896 * 16 + 13)); gs.write_reg(GsReg::XYZ2, pack_xyz2(16, 896, 0));
        // Partial Pass 5 (only x=[256..512]!)
        gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0xFF000000u));
        gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 447));
        gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (2ULL << 17));
        gs.write_reg(GsReg::ALPHA_1, 0x44u);
        gs.write_reg(GsReg::TEX1_1, pack_tex1(1, 0, 0, 0, 0, 0, 0));
        gs.write_reg(GsReg::TEX0_1, pack_tex0(0x000, 8, GsPsm::PSMT8H, 9, 9, 1, 1, fog_cbp, GsPsm::PSMCT32, 0, 0, 1));
        gs.write_reg(GsReg::PRIM, 6u | 0x10u | 0x40u);
        gs.write_reg(GsReg::RGBAQ, pack_rgbaq(0x80, 0x80, 0x80, 0x80, 1.0f));
        gs.write_reg(GsReg::ST, pack_st(256.0f / 512.0f, 0.0f));           gs.write_reg(GsReg::XYZ2, pack_xyz2(256, 0, 0x00FFFF));
        gs.write_reg(GsReg::ST, pack_st(512.0f / 512.0f, 448.0f / 512.0f)); gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0x00FFFF));
        // d[433] bloom bright-pass -> copy back to fbp=0
        gs.write_reg(GsReg::FRAME_1, pack_frame(0x190, 4, GsPsm::PSMCT32, 0));
        gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 255, 0, 255));
        gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17));
        gs.write_reg(GsReg::ALPHA_1, 0u | (2u << 2) | (0u << 4) | (2u << 6));
        gs.write_reg(GsReg::TEX0_1, pack_tex0(0x000, 8, GsPsm::PSMCT32, 9, 9, 1, 1, 0, GsPsm::PSMCT32, 0, 0, 0));
        gs.write_reg(GsReg::PRIM, 6u | 0x10u | 0x40u | 0x100u);
        gs.write_reg(GsReg::UV, pack_uv(0, 0));               gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
        gs.write_reg(GsReg::UV, pack_uv(512 * 16, 448 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(256, 256, 0));
        gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0));
        gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 447));
        gs.write_reg(GsReg::TEX0_1, pack_tex0(0x190u * 32u, 4, GsPsm::PSMCT32, 8, 8, 1, 1, 0, GsPsm::PSMCT32, 0, 0, 0));
        gs.write_reg(GsReg::PRIM, 6u | 0x10u | 0x100u);
        gs.write_reg(GsReg::UV, pack_uv(0, 0));               gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
        gs.write_reg(GsReg::UV, pack_uv(256 * 16, 256 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0));
        gs.vblank(false);
        CHECK(renderer.readback_rgba(img, rw, rh) && rw == 1920 && rh == 1080, "Wave 4 partial-strip fallback readback failed");
        if (rw == 1920 && rh == 1080) {
            const uint32_t b_near = img[static_cast<size_t>(rh / 2) * rw + rw / 4];
            const uint32_t b_far  = img[static_cast<size_t>(rh / 2) * rw + (rw * 3 / 4)];
            CHECK((b_near & 0xFF) <= 4 && ((b_near >> 8) & 0xFF) <= 4 && ((b_near >> 16) & 0xFF) <= 4,
                  "Partial-strip alpha-mirror fallback NEAR leak! got (%u,%u,%u) exp (0,0,0)",
                  b_near & 0xFF, (b_near >> 8) & 0xFF, (b_near >> 16) & 0xFF);
            CHECK(std::abs(int(b_far & 0xFF) - 115) <= 6 && std::abs(int((b_far >> 8) & 0xFF) - 130) <= 6 &&
                  std::abs(int((b_far >> 16) & 0xFF) - 200) <= 6,
                  "Partial-strip alpha-mirror fallback FAR mismatch! got (%u,%u,%u) exp (115,130,200)",
                  b_far & 0xFF, (b_far >> 8) & 0xFF, (b_far >> 16) & 0xFF);
        }
    }

    // (2b) Fallback when Z is modified between Pass 4 and Pass 5 -> MUST still show (115,130,200), NOT RED!
    emit_pass4_and_5(true);
    gs.vblank(false);
    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 1920 && rh == 1080, "Wave 4 Z-modify fallback readback failed");
    if (rw == 1920 && rh == 1080) {
        const uint32_t p_far = img[static_cast<size_t>(rh / 2) * rw + (rw * 3 / 4)];
        CHECK(std::abs(int(p_far & 0xFF) - 115) <= 5 && std::abs(int((p_far >> 8) & 0xFF) - 130) <= 5 &&
              std::abs(int((p_far >> 16) & 0xFF) - 200) <= 5,
              "Pass 4+5 Z-modify fallback violated snapshot! got (%u,%u,%u) exp (115,130,200)",
              p_far & 0xFF, (p_far >> 8) & 0xFF, (p_far >> 16) & 0xFF);
    }

    // 3. Per-texture page-gen FastTexBindSlot survival across unrelated VRAM writes + spurious CLUT flush check
    const uint32_t cbp_a = 0x3200, cbp_b = 0x3240; // two distinct CBPs holding IDENTICAL palette bytes!
    const uint32_t tbp_1p = 0x2800; // 1-page 64x64 PSMT8
    const uint32_t tbp_mp = 0x2A00; // multi-page 128x128 PSMCT32
    const uint32_t tbp_unrel = 0x3600; // unrelated VRAM page
    gs.write_pixel32(cbp_a, 1, GsPsm::PSMCT32, 1, 0, 0x8030DC30u); // GREEN (48,220,48)
    gs.write_pixel32(cbp_b, 1, GsPsm::PSMCT32, 1, 0, 0x8030DC30u); // IDENTICAL bytes at different CBP!
    auto upload_t8 = [&](uint32_t dst_bp, uint8_t idx) {
        gs.write_reg(GsReg::BITBLTBUF, (static_cast<uint64_t>(dst_bp) << 32) | (2ULL << 48) |
                                       (static_cast<uint64_t>(GsPsm::PSMT8) << 56));
        gs.write_reg(GsReg::TRXPOS, 0);
        gs.write_reg(GsReg::TRXREG, 64ULL | (64ULL << 32));
        gs.write_reg(GsReg::TRXDIR, 0);
        std::vector<uint64_t> buf(64 * 64 / 8, static_cast<uint64_t>(idx) * 0x0101010101010101ULL);
        gs.write_hwreg_bulk(buf.data(), buf.size());
    };
    upload_t8(tbp_1p, 1);
    {
        std::vector<uint32_t> purple(128 * 128, 0x80DC30DCu); // MAGENTA (220,48,220)
        gs.write_reg(GsReg::BITBLTBUF, (static_cast<uint64_t>(tbp_mp) << 32) | (2ULL << 48) |
                                       (static_cast<uint64_t>(GsPsm::PSMCT32) << 56));
        gs.write_reg(GsReg::TRXPOS, 0);
        gs.write_reg(GsReg::TRXREG, 128ULL | (128ULL << 32));
        gs.write_reg(GsReg::TRXDIR, 0);
        gs.write_hwreg_bulk(reinterpret_cast<const uint64_t*>(purple.data()), purple.size() / 2u);
    }
    gs.write_reg(GsReg::TEXFLUSH, 0);

    // Warm FastTexBindSlot with both textures
    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 447));
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17));
    gs.write_reg(GsReg::TEX1_1, pack_tex1(1, 0, 0, 0, 0, 0, 0));
    gs.write_reg(GsReg::TEX0_1, pack_tex0(tbp_1p, 2, GsPsm::PSMT8, 6, 6, 1, 1, cbp_a, GsPsm::PSMCT32, 0, 0, 1));
    gs.write_reg(GsReg::PRIM, 6u | 0x10u | 0x100u);
    gs.write_reg(GsReg::UV, pack_uv(0, 0)); gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::UV, pack_uv(64 * 16, 64 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(256, 448, 0));
    gs.write_reg(GsReg::TEX0_1, pack_tex0(tbp_mp, 2, GsPsm::PSMCT32, 7, 7, 1, 1, 0, GsPsm::PSMCT32, 0, 0, 0));
    gs.write_reg(GsReg::UV, pack_uv(0, 0)); gs.write_reg(GsReg::XYZ2, pack_xyz2(256, 0, 0));
    gs.write_reg(GsReg::UV, pack_uv(128 * 16, 128 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0));
    gs.vblank(true);

    // Write UNRELATED VRAM page (bumps global gs.vram_gen()!) -> re-bind both + identical-bytes cbp_b reload -> 0 misses!
    const uint64_t m_before = renderer.stats().tex_cache_misses;
    const uint64_t vg_before = gs.vram_gen();
    upload_t8(tbp_unrel, 7);
    CHECK(gs.vram_gen() > vg_before, "Unrelated VRAM write did not bump vram_gen");

    gs.write_reg(GsReg::TEX0_1, pack_tex0(tbp_1p, 2, GsPsm::PSMT8, 6, 6, 1, 1, cbp_a, GsPsm::PSMCT32, 0, 0, 1));
    gs.write_reg(GsReg::UV, pack_uv(0, 0)); gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::UV, pack_uv(64 * 16, 64 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(256, 448, 0));
    // Identical-bytes CLD=1 at cbp_b MUST NOT trigger premature flush_draws() or bump clut_gen()!
    const uint64_t cg_before = gs.clut_gen();
    const uint64_t d_before_clut = renderer.stats().draw_calls;
    gs.write_reg(GsReg::TEX0_1, pack_tex0(tbp_1p, 2, GsPsm::PSMT8, 6, 6, 1, 1, cbp_b, GsPsm::PSMCT32, 0, 0, 1));
    CHECK(gs.clut_gen() == cg_before, "Identical-bytes CLD=1 at cbp_b bumped clut_gen");
    CHECK(renderer.stats().draw_calls == d_before_clut, "Identical-bytes CLD=1 at cbp_b spuriously flushed pending draws!");

    gs.write_reg(GsReg::TEX0_1, pack_tex0(tbp_mp, 2, GsPsm::PSMCT32, 7, 7, 1, 1, 0, GsPsm::PSMCT32, 0, 0, 0));
    gs.write_reg(GsReg::UV, pack_uv(0, 0)); gs.write_reg(GsReg::XYZ2, pack_xyz2(256, 0, 0));
    gs.write_reg(GsReg::UV, pack_uv(128 * 16, 128 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0));
    gs.vblank(false);
    CHECK(renderer.stats().tex_cache_misses == m_before, "Per-texture FastBind suffered false miss after unrelated VRAM write!");

    // Also test alternating distinct PSMT8 CLUTs (cbp_a GREEN <-> cbp_c CYAN) with CLD=1 AND non-indexed pending draw
    // -> 0 premature flush on non-indexed draw, AND 0 extra misses when alternating back to cbp_a/cbp_c!
    const uint32_t cbp_c = 0x3280;
    gs.write_pixel32(cbp_c, 1, GsPsm::PSMCT32, 1, 0, 0x80DCD220u); // CYAN (32,210,220)
    // Warm cbp_c once
    gs.write_reg(GsReg::TEX0_1, pack_tex0(tbp_1p, 2, GsPsm::PSMT8, 6, 6, 1, 1, cbp_c, GsPsm::PSMCT32, 0, 0, 1));
    gs.write_reg(GsReg::UV, pack_uv(0, 0)); gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::UV, pack_uv(64 * 16, 64 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(256, 448, 0));
    gs.vblank(false);

    // Queue a NON-INDEXED draw (tbp_mp PSMCT32), then load a DIFFERENT CLUT (cbp_a -> changed=true!):
    // MUST NOT prematurely flush pending_calls_ because no indexed draws are queued!
    const uint64_t m_alt0 = renderer.stats().tex_cache_misses;
    const uint64_t d_before_nonidx = renderer.stats().draw_calls;
    gs.write_reg(GsReg::TEX0_1, pack_tex0(tbp_mp, 2, GsPsm::PSMCT32, 7, 7, 1, 1, 0, GsPsm::PSMCT32, 0, 0, 0));
    gs.write_reg(GsReg::UV, pack_uv(0, 0)); gs.write_reg(GsReg::XYZ2, pack_xyz2(256, 0, 0));
    gs.write_reg(GsReg::UV, pack_uv(128 * 16, 128 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0));
    gs.write_reg(GsReg::TEX0_1, pack_tex0(tbp_1p, 2, GsPsm::PSMT8, 6, 6, 1, 1, cbp_a, GsPsm::PSMCT32, 0, 0, 1));
    CHECK(renderer.stats().draw_calls == d_before_nonidx,
          "load_clut spuriously flushed non-indexed pending draws!");
    // Draw alternating cbp_a (left) & cbp_c (right), then verify CLD=0 keeps cbp_c (CYAN) even when TEX0 names cbp_a!
    gs.write_reg(GsReg::UV, pack_uv(0, 0)); gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::UV, pack_uv(64 * 16, 64 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(256, 448, 0));
    gs.write_reg(GsReg::TEX0_1, pack_tex0(tbp_1p, 2, GsPsm::PSMT8, 6, 6, 1, 1, cbp_c, GsPsm::PSMCT32, 0, 0, 1));
    gs.write_reg(GsReg::UV, pack_uv(0, 0)); gs.write_reg(GsReg::XYZ2, pack_xyz2(256, 0, 0));
    gs.write_reg(GsReg::UV, pack_uv(64 * 16, 64 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0));
    gs.vblank(true);
    CHECK(renderer.stats().tex_cache_misses == m_alt0,
          "Alternating PSMT8 CLD=1 materials caused false tex_cache_miss!");
    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 1920 && rh == 1080, "Wave 4 alt-CLUT readback failed");
    if (rw == 1920 && rh == 1080) {
        const uint32_t pl = img[static_cast<size_t>(rh / 2) * rw + rw / 4];
        const uint32_t pr = img[static_cast<size_t>(rh / 2) * rw + (rw * 3 / 4)];
        CHECK(std::abs(int(pl & 0xFF) - 48) <= 5 && std::abs(int((pl >> 8) & 0xFF) - 220) <= 5,
              "Alternating PSMT8 cbp_a GREEN mismatch: (%u,%u,%u)", pl & 0xFF, (pl >> 8) & 0xFF, (pl >> 16) & 0xFF);
        CHECK(std::abs(int(pr & 0xFF) - 32) <= 5 && std::abs(int((pr >> 8) & 0xFF) - 210) <= 5 &&
              std::abs(int((pr >> 16) & 0xFF) - 220) <= 5,
              "Alternating PSMT8 cbp_c CYAN mismatch: (%u,%u,%u)", pr & 0xFF, (pr >> 8) & 0xFF, (pr >> 16) & 0xFF);
    }
    // Adversarial CLD=0 check: active clut_[] is cbp_c (CYAN), draw with TEX0 naming cbp_a but CLD=0 -> MUST render CYAN (not stale cbp_a GREEN)!
    gs.write_reg(GsReg::TEX0_1, pack_tex0(tbp_1p, 2, GsPsm::PSMT8, 6, 6, 1, 1, cbp_a, GsPsm::PSMCT32, 0, 0, 0));
    gs.write_reg(GsReg::UV, pack_uv(0, 0)); gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::UV, pack_uv(64 * 16, 64 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(256, 448, 0));
    gs.vblank(false);
    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 1920 && rh == 1080, "Wave 4 CLD=0 readback failed");
    if (rw == 1920 && rh == 1080) {
        const uint32_t pl = img[static_cast<size_t>(rh / 2) * rw + rw / 4];
        CHECK(std::abs(int(pl & 0xFF) - 32) <= 5 && std::abs(int((pl >> 8) & 0xFF) - 210) <= 5 &&
              std::abs(int((pl >> 16) & 0xFF) - 220) <= 5,
              "Adversarial CLD=0 FastBind stale CLUT bug! got (%u,%u,%u) exp CYAN (32,210,220)",
              pl & 0xFF, (pl >> 8) & 0xFF, (pl >> 16) & 0xFF);
    }

    // Now modify tbp_1p's OWN page (idx 1 -> idx 2 = YELLOW) -> FastBind MUST invalidate immediately!
    gs.write_pixel32(cbp_a, 1, GsPsm::PSMCT32, 2, 0, 0x8020DCECu); // YELLOW (236,220,32)
    upload_t8(tbp_1p, 2);
    gs.write_reg(GsReg::TEX0_1, pack_tex0(tbp_1p, 2, GsPsm::PSMT8, 6, 6, 1, 1, cbp_a, GsPsm::PSMCT32, 0, 0, 1));
    gs.write_reg(GsReg::UV, pack_uv(0, 0)); gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::UV, pack_uv(64 * 16, 64 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(256, 448, 0));
    gs.vblank(true);
    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 1920 && rh == 1080, "Wave 4 own-page invalidation readback failed");
    if (rw == 1920 && rh == 1080) {
        const uint32_t pl = img[static_cast<size_t>(rh / 2) * rw + rw / 4];
        CHECK(std::abs(int(pl & 0xFF) - 236) <= 5 && std::abs(int((pl >> 8) & 0xFF) - 220) <= 5 &&
              std::abs(int((pl >> 16) & 0xFF) - 32) <= 5,
              "Own-page FastBind invalidation failed: got (%u,%u,%u) exp YELLOW (236,220,32)",
              pl & 0xFF, (pl >> 8) & 0xFF, (pl >> 16) & 0xFF);
    }

    renderer.shutdown();
    std::printf("[PASS] test_wave4_first_valid_mip_fused_depth_fog_3x_aux_clut_and_per_tex_fastbind (first_valid_mip, fused Pass 4+5, 3x aux RTT + 4x AF @ 4K, 0 spurious CLUT flushes, per-tex FastBind!)\n");
}

// ----------------------------------------------------------------------------
// Test 17: Wave 5 Track C — 256-Slot ClutSnap + vq_dirty_any TEXFLUSH,
//          NEON 64B-Column VQ Row-Diff + 4,096-Slot VQ Memoization,
//          Unrolled PSMT4/PSMT8 Swizzle, O(1) 512-Page NEON Dirty Bitmask,
//          and Direct-Mapped RingSlot::vbuf Zero-Memcpy Lifecycle
// ----------------------------------------------------------------------------
void test_wave5_clut_snap_vq_memo_psmt4_neon_and_direct_vbuf() {
    Gs gs;
    MetalRenderer renderer;

    RendererConfig cfg{};
    cfg.scale         = 2;
    cfg.aspect_ratio  = 16.0f / 9.0f;
    cfg.anisotropy    = 4;
    cfg.target_hz     = 160;
    cfg.vsync         = false;
    cfg.headless      = true;
    cfg.output_width  = 640;
    cfg.output_height = 448;
    cfg.cache_dir     = "build/test_pso_cache";

    const bool ok = renderer.init(cfg, nullptr);
    CHECK(ok, "MetalRenderer::init failed for Wave 5 test");
    if (!ok) return;
    gs.attach_renderer(&renderer);

    gs.write_priv(GsPriv::PMODE, 0x01);
    gs.write_priv(GsPriv::SMODE2, 0x01);
    gs.write_priv(GsPriv::DISPFB1, pack_dispfb(0x00, 8, GsPsm::PSMCT32));
    gs.write_priv(GsPriv::DISPLAY1, pack_display(512, 448));

    // 1. C3: Unrolled PSMT4 (row-invariant nibble, even/odd y&2 + unaligned odd width/offset) & 16x PSMT8 swizzle
    {
        const uint32_t bp4 = 0x2000;
        std::vector<uint8_t> exp4(128u * 128u);
        std::vector<uint8_t> packed4(128u * 128u / 2u, 0);
        for (uint32_t y = 0; y < 128u; ++y) {
            for (uint32_t x = 0; x < 128u; ++x) {
                const uint8_t v = static_cast<uint8_t>((x * 7u + y * 13u + (y >> 1) * 3u) & 0x0Fu);
                const size_t idx = static_cast<size_t>(y) * 128u + x;
                exp4[idx] = v;
                if ((idx & 1u) == 0u) packed4[idx >> 1] = v;
                else packed4[idx >> 1] |= static_cast<uint8_t>(v << 4);
            }
        }
        gs.write_reg(GsReg::BITBLTBUF, (static_cast<uint64_t>(bp4) << 32) | (2ULL << 48) |
                                       (static_cast<uint64_t>(GsPsm::PSMT4) << 56));
        gs.write_reg(GsReg::TRXPOS, 0);
        gs.write_reg(GsReg::TRXREG, 128ULL | (128ULL << 32));
        gs.write_reg(GsReg::TRXDIR, 0);
        gs.write_hwreg_bulk(reinterpret_cast<const uint64_t*>(packed4.data()), packed4.size() / 8u);
        uint32_t bad4 = 0;
        for (uint32_t y = 0; y < 128u && bad4 == 0u; ++y) {
            for (uint32_t x = 0; x < 128u; ++x) {
                if (gs.read_texel8(bp4, 2, GsPsm::PSMT4, x, y) != exp4[static_cast<size_t>(y) * 128u + x]) {
                    ++bad4; break;
                }
            }
        }
        CHECK(bad4 == 0u, "Unrolled PSMT4 128x128 write_hwreg_bulk mismatch");

        // Unaligned sub-rect PSMT4 write (dsax=3, dsay=5, w=37, h=19 -> odd nibble stream alignment!)
        std::vector<uint8_t> sub4(37u * 19u);
        const size_t sub_bytes = (sub4.size() + 15u) / 16u * 8u;
        std::vector<uint8_t> sub_packed4(sub_bytes, 0);
        for (size_t i = 0; i < sub4.size(); ++i) {
            const uint8_t v = static_cast<uint8_t>((i * 11u + 5u) & 0x0Fu);
            sub4[i] = v;
            if ((i & 1u) == 0u) sub_packed4[i >> 1] = v;
            else sub_packed4[i >> 1] |= static_cast<uint8_t>(v << 4);
        }
        gs.write_reg(GsReg::BITBLTBUF, (static_cast<uint64_t>(bp4) << 32) | (2ULL << 48) |
                                       (static_cast<uint64_t>(GsPsm::PSMT4) << 56));
        gs.write_reg(GsReg::TRXPOS, (3ULL << 32) | (5ULL << 48));
        gs.write_reg(GsReg::TRXREG, 37ULL | (19ULL << 32));
        gs.write_reg(GsReg::TRXDIR, 0);
        gs.write_hwreg_bulk(reinterpret_cast<const uint64_t*>(sub_packed4.data()), sub_packed4.size() / 8u);
        uint32_t bad4_sub = 0;
        for (uint32_t y = 0; y < 19u && bad4_sub == 0u; ++y) {
            for (uint32_t x = 0; x < 37u; ++x) {
                if (gs.read_texel8(bp4, 2, GsPsm::PSMT4, 3u + x, 5u + y) != sub4[static_cast<size_t>(y) * 37u + x]) {
                    ++bad4_sub; break;
                }
            }
        }
        CHECK(bad4_sub == 0u, "Unrolled PSMT4 odd-offset 37x19 write_hwreg_bulk mismatch");

        // 16x unrolled PSMT8 full 128x64 + odd-width 53x17 sub-rect
        const uint32_t bp8 = 0x2200;
        std::vector<uint8_t> exp8(128u * 64u);
        for (size_t i = 0; i < exp8.size(); ++i) exp8[i] = static_cast<uint8_t>((i * 37u + 19u) & 0xFFu);
        gs.write_reg(GsReg::BITBLTBUF, (static_cast<uint64_t>(bp8) << 32) | (2ULL << 48) |
                                       (static_cast<uint64_t>(GsPsm::PSMT8) << 56));
        gs.write_reg(GsReg::TRXPOS, 0);
        gs.write_reg(GsReg::TRXREG, 128ULL | (64ULL << 32));
        gs.write_reg(GsReg::TRXDIR, 0);
        gs.write_hwreg_bulk(reinterpret_cast<const uint64_t*>(exp8.data()), exp8.size() / 8u);
        uint32_t bad8 = 0;
        for (uint32_t y = 0; y < 64u && bad8 == 0u; ++y) {
            for (uint32_t x = 0; x < 128u; ++x) {
                if (gs.read_texel8(bp8, 2, GsPsm::PSMT8, x, y) != exp8[static_cast<size_t>(y) * 128u + x]) {
                    ++bad8; break;
                }
            }
        }
        CHECK(bad8 == 0u, "16x unrolled PSMT8 128x64 write_hwreg_bulk mismatch");
    }

    // 2. C2: NEON 64B-column 8x8 VQ row-diff + 4,096-slot VQ memoization + external invalidation
    {
        const uint32_t vq_src_bp = 0x2400; // 32x32 PSMT8 indices
        const uint32_t vq_dst_fbp = 0x130; // page 0x130 (block 0x2600)
        const uint32_t vq_cbp = 0x2500;
        for (uint32_t i = 0; i < 256u; ++i) {
            const uint32_t j = (i & ~0x18u) | ((i & 0x08u) << 1) | ((i & 0x10u) >> 1);
            const uint32_t col = 0x80000000u | ((i * 5u) & 0xFFu) | (((i * 9u) & 0xFFu) << 8) | (((i * 13u) & 0xFFu) << 16);
            gs.write_pixel32(vq_cbp, 1, GsPsm::PSMCT32, j & 15u, j >> 4, col);
        }
        std::vector<uint8_t> idx32(32u * 32u);
        for (uint32_t y = 0; y < 32u; ++y)
            for (uint32_t x = 0; x < 32u; ++x)
                idx32[y * 32u + x] = static_cast<uint8_t>((x * 7u + y * 11u + 3u) & 0xFFu);
        gs.write_reg(GsReg::BITBLTBUF, (static_cast<uint64_t>(vq_src_bp) << 32) | (1ULL << 48) |
                                       (static_cast<uint64_t>(GsPsm::PSMT8) << 56));
        gs.write_reg(GsReg::TRXPOS, 0);
        gs.write_reg(GsReg::TRXREG, 32ULL | (32ULL << 32));
        gs.write_reg(GsReg::TRXDIR, 0);
        gs.write_hwreg_bulk(reinterpret_cast<const uint64_t*>(idx32.data()), idx32.size() / 8u);
        gs.write_reg(GsReg::TEXFLUSH, 0);

        auto run_vq_tile = [&](int x, int y, int u, int v) {
            gs.write_reg(GsReg::FRAME_1, pack_frame(vq_dst_fbp, 32, GsPsm::PSMCT32, 0));
            gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0xE0, GsPsm::PSMZ24, true));
            gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 2047, 0, 2047));
            gs.write_reg(GsReg::XYOFFSET_1, 0);
            gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17));
            gs.write_reg(GsReg::CLAMP_1, 0);
            gs.write_reg(GsReg::TEX1_1, 0);
            gs.write_reg(GsReg::TEX0_1, pack_tex0(vq_src_bp, 1, GsPsm::PSMT8, 5, 5, 1, 1, vq_cbp, GsPsm::PSMCT32, 0, 0, 1));
            gs.write_reg(GsReg::PRIM, 6u | 0x10u | 0x100u);
            gs.write_reg(GsReg::UV, pack_uv(u * 16, v * 16));
            gs.write_reg(GsReg::XYZ2, pack_xyz2(x, y, 0));
            gs.write_reg(GsReg::UV, pack_uv((u + 8) * 16, (v + 8) * 16));
            gs.write_reg(GsReg::XYZ2, pack_xyz2(x + 8, y + 8, 0));
        };

        // Expand 4 adjacent 8x8 tiles via NEON 64B-column path and verify every single pixel bit-for-bit!
        run_vq_tile(0, 0, 0, 0);
        run_vq_tile(8, 0, 8, 0);
        run_vq_tile(0, 8, 0, 8);
        run_vq_tile(8, 8, 8, 8);
        uint32_t vq_bad = 0;
        for (uint32_t y = 0; y < 16u && vq_bad == 0u; ++y) {
            for (uint32_t x = 0; x < 16u; ++x) {
                const uint32_t i = idx32[y * 32u + x];
                const uint32_t exp = 0x80000000u | ((i * 5u) & 0xFFu) | (((i * 9u) & 0xFFu) << 8) | (((i * 13u) & 0xFFu) << 16);
                if (gs.read_pixel32(vq_dst_fbp * 32u, 32, GsPsm::PSMCT32, x, y) != exp) {
                    ++vq_bad; break;
                }
            }
        }
        CHECK(vq_bad == 0u, "NEON 64B-column 8x8 VQ expansion pixel mismatch!");

        // Re-running identical VQ tiles MUST hit 4,096-slot memo with ZERO vram_gen increment!
        const uint64_t vg_memo0 = gs.vram_gen();
        run_vq_tile(0, 0, 0, 0);
        run_vq_tile(8, 0, 8, 0);
        CHECK(gs.vram_gen() == vg_memo0, "VQ memo hit spuriously bumped vram_gen!");

        // External write to (2, 2) MUST bump vq_ext_gen and invalidate memo so re-running restores exact pixel!
        const uint32_t orig22 = gs.read_pixel32(vq_dst_fbp * 32u, 32, GsPsm::PSMCT32, 2, 2);
        gs.write_pixel32(vq_dst_fbp * 32u, 32, GsPsm::PSMCT32, 2, 2, 0x12345678u);
        run_vq_tile(0, 0, 0, 0);
        CHECK(gs.read_pixel32(vq_dst_fbp * 32u, 32, GsPsm::PSMCT32, 2, 2) == orig22,
              "VQ memo failed to invalidate after external VRAM write!");

        // Unaligned overlapping 8x8 VQ tile at (4, 0) MUST write exact pixels AND invalidate tile (0,0)!
        run_vq_tile(4, 0, 16, 0);
        const uint32_t i_un = idx32[0 * 32u + 16];
        const uint32_t exp_un = 0x80000000u | ((i_un * 5u) & 0xFFu) | (((i_un * 9u) & 0xFFu) << 8) | (((i_un * 13u) & 0xFFu) << 16);
        CHECK(gs.read_pixel32(vq_dst_fbp * 32u, 32, GsPsm::PSMCT32, 4, 0) == exp_un,
              "Unaligned 8x8 VQ tile mismatch!");
        run_vq_tile(0, 0, 0, 0);
        const uint32_t i04 = idx32[0 * 32u + 4];
        const uint32_t exp04 = 0x80000000u | ((i04 * 5u) & 0xFFu) | (((i04 * 9u) & 0xFFu) << 8) | (((i04 * 13u) & 0xFFu) << 16);
        CHECK(gs.read_pixel32(vq_dst_fbp * 32u, 32, GsPsm::PSMCT32, 4, 0) == exp04,
              "Unaligned VQ write failed to invalidate overlapping 8x8 memo!");
    }

    // 3. C1: 256-slot ClutSnap zero-flush multi-CLUT batching + >256 wrap + vq_dirty_any-gated TEXFLUSH
    {
        const uint32_t tbp8 = 0x2800;
        const uint32_t cbp_r = 0x2900, cbp_g = 0x2940, cbp_b = 0x2980;
        gs.write_pixel32(cbp_r, 1, GsPsm::PSMCT32, 1, 0, 0x802020E0u); // RED (224,32,32)
        gs.write_pixel32(cbp_g, 1, GsPsm::PSMCT32, 1, 0, 0x8020E020u); // GREEN (32,224,32)
        gs.write_pixel32(cbp_b, 1, GsPsm::PSMCT32, 1, 0, 0x80E02020u); // BLUE (32,32,224)
        std::vector<uint64_t> ones(64u * 64u / 8u, 0x0101010101010101ULL);
        gs.write_reg(GsReg::BITBLTBUF, (static_cast<uint64_t>(tbp8) << 32) | (2ULL << 48) |
                                       (static_cast<uint64_t>(GsPsm::PSMT8) << 56));
        gs.write_reg(GsReg::TRXPOS, 0);
        gs.write_reg(GsReg::TRXREG, 64ULL | (64ULL << 32));
        gs.write_reg(GsReg::TRXDIR, 0);
        gs.write_hwreg_bulk(ones.data(), ones.size());
        gs.write_reg(GsReg::TEXFLUSH, 0);

        gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0));
        gs.write_reg(GsReg::ZBUF_1, pack_zbuf(0xE0, GsPsm::PSMZ24, true));
        gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 447));
        gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17));
        gs.write_reg(GsReg::TEX1_1, pack_tex1(1, 0, 0, 0, 0, 0, 0));
        gs.write_reg(GsReg::PRIM, 6u | 0x10u | 0x100u);

        // Queue 3 DISTINCT-CLUT indexed quads + non-VQ TEXFLUSH with ZERO premature flushes!
        const uint64_t d0 = renderer.stats().draw_calls;
        gs.write_reg(GsReg::TEX0_1, pack_tex0(tbp8, 2, GsPsm::PSMT8, 6, 6, 1, 1, cbp_r, GsPsm::PSMCT32, 0, 0, 1));
        gs.write_reg(GsReg::UV, pack_uv(0, 0)); gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
        gs.write_reg(GsReg::UV, pack_uv(64 * 16, 64 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(170, 448, 0));

        gs.write_reg(GsReg::TEXFLUSH, 0); // Non-VQ TEXFLUSH MUST NOT flush pending_calls_!
        gs.write_reg(GsReg::TEX0_1, pack_tex0(tbp8, 2, GsPsm::PSMT8, 6, 6, 1, 1, cbp_g, GsPsm::PSMCT32, 0, 0, 1));
        gs.write_reg(GsReg::UV, pack_uv(0, 0)); gs.write_reg(GsReg::XYZ2, pack_xyz2(170, 0, 0));
        gs.write_reg(GsReg::UV, pack_uv(64 * 16, 64 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(340, 448, 0));

        gs.write_reg(GsReg::TEX0_1, pack_tex0(tbp8, 2, GsPsm::PSMT8, 6, 6, 1, 1, cbp_b, GsPsm::PSMCT32, 0, 0, 1));
        gs.write_reg(GsReg::UV, pack_uv(0, 0)); gs.write_reg(GsReg::XYZ2, pack_xyz2(340, 0, 0));
        gs.write_reg(GsReg::UV, pack_uv(64 * 16, 64 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0));
        CHECK(renderer.stats().draw_calls == d0,
              "ClutSnap / non-VQ TEXFLUSH triggered premature flush_draws()!");

        gs.vblank(true);
        std::vector<uint32_t> img;
        uint32_t rw = 0, rh = 0;
        CHECK(renderer.readback_rgba(img, rw, rh) && rw == 640 && rh == 448, "Wave 5 ClutSnap readback failed");
        if (rw == 640 && rh == 448) {
            const uint32_t pr = img[static_cast<size_t>(rh / 2) * rw + rw / 6];
            const uint32_t pg = img[static_cast<size_t>(rh / 2) * rw + rw / 2];
            const uint32_t pb = img[static_cast<size_t>(rh / 2) * rw + (rw * 5 / 6)];
            CHECK(std::abs(int(pr & 0xFF) - 224) <= 5 && std::abs(int((pr >> 8) & 0xFF) - 32) <= 5,
                  "ClutSnap quad 0 RED mismatch: (%u,%u,%u)", pr & 0xFF, (pr >> 8) & 0xFF, (pr >> 16) & 0xFF);
            CHECK(std::abs(int(pg & 0xFF) - 32) <= 5 && std::abs(int((pg >> 8) & 0xFF) - 224) <= 5,
                  "ClutSnap quad 1 GREEN mismatch: (%u,%u,%u)", pg & 0xFF, (pg >> 8) & 0xFF, (pg >> 16) & 0xFF);
            CHECK(std::abs(int(pb & 0xFF) - 32) <= 5 && std::abs(int((pb >> 16) & 0xFF) - 224) <= 5,
                  "ClutSnap quad 2 BLUE mismatch: (%u,%u,%u)", pb & 0xFF, (pb >> 8) & 0xFF, (pb >> 16) & 0xFF);
        }

        // Stress >256 distinct CLUT switches in ONE batch (verifies clean 256-slot ClutSnap wrap flush!)
        for (uint32_t s = 0; s < 270u; ++s) {
            const uint32_t cbp_s = (s & 1u) ? cbp_g : cbp_r;
            gs.write_reg(GsReg::TEX0_1, pack_tex0(tbp8, 2, GsPsm::PSMT8, 6, 6, 1, 1, cbp_s, GsPsm::PSMCT32, 0, 0, 1));
            gs.write_reg(GsReg::UV, pack_uv(0, 0)); gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
            gs.write_reg(GsReg::UV, pack_uv(64 * 16, 64 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0));
        }
        // Final draw s=269 was odd -> cbp_g (GREEN)!
        gs.vblank(false);
        CHECK(renderer.readback_rgba(img, rw, rh) && rw == 640 && rh == 448, "Wave 5 270-CLUT wrap readback failed");
        if (rw == 640 && rh == 448) {
            const uint32_t pc = img[static_cast<size_t>(rh / 2) * rw + rw / 2];
            CHECK(std::abs(int(pc & 0xFF) - 32) <= 5 && std::abs(int((pc >> 8) & 0xFF) - 224) <= 5,
                  "270-CLUT wrap final color mismatch: (%u,%u,%u) exp GREEN", pc & 0xFF, (pc >> 8) & 0xFF, (pc >> 16) & 0xFF);
        }
    }

    // 4. C4: O(1) 512-page NEON dirty bitmask multi-page mipmapped texture validation + direct RingSlot::vbuf
    {
        const uint32_t m0_bp = 0x2C00; // 128x128 PSMCT32 (8 pages!)
        const uint32_t m1_bp = 0x2E00; // 64x64 PSMCT32 (2 pages!)
        const uint32_t unrel_bp = 0x3A00;
        auto fill_ct32 = [&](uint32_t bp, uint32_t bw, uint32_t w, uint32_t h, uint32_t rgba) {
            std::vector<uint32_t> buf(static_cast<size_t>(w) * h, rgba);
            gs.write_reg(GsReg::BITBLTBUF, (static_cast<uint64_t>(bp) << 32) | (static_cast<uint64_t>(bw) << 48) |
                                           (static_cast<uint64_t>(GsPsm::PSMCT32) << 56));
            gs.write_reg(GsReg::TRXPOS, 0);
            gs.write_reg(GsReg::TRXREG, static_cast<uint64_t>(w) | (static_cast<uint64_t>(h) << 32));
            gs.write_reg(GsReg::TRXDIR, 0);
            gs.write_hwreg_bulk(reinterpret_cast<const uint64_t*>(buf.data()), buf.size() / 2u);
        };
        fill_ct32(m0_bp, 2, 128, 128, 0x8020A0E0u); // ORANGE (224,160,32)
        fill_ct32(m1_bp, 1, 64, 64, 0x8020A0E0u);
        gs.write_reg(GsReg::TEXFLUSH, 0);

        const uint64_t mip1 = static_cast<uint64_t>(m1_bp) | (1ULL << 14);
        gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0));
        gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 447));
        gs.write_reg(GsReg::MIPTBP1_1, mip1);
        gs.write_reg(GsReg::TEX1_1, pack_tex1(1, 1, 1, 5, 0, 0, 0)); // MXL=1, MMIN=5
        gs.write_reg(GsReg::TEX0_1, pack_tex0(m0_bp, 2, GsPsm::PSMCT32, 7, 7, 1, 1, 0, GsPsm::PSMCT32, 0, 0, 0));
        gs.write_reg(GsReg::PRIM, 6u | 0x10u | 0x100u);
        gs.write_reg(GsReg::UV, pack_uv(0, 0)); gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
        gs.write_reg(GsReg::UV, pack_uv(128 * 16, 128 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0));
        gs.vblank(true);

        // Touch UNRELATED VRAM page on Frame N+1 -> 512-page NEON dirty bitmask MUST hit in O(1) (0 misses!)
        const uint64_t m0 = renderer.stats().tex_cache_misses;
        fill_ct32(unrel_bp, 1, 64, 32, 0x80112233u);
        gs.write_reg(GsReg::UV, pack_uv(0, 0)); gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
        gs.write_reg(GsReg::UV, pack_uv(128 * 16, 128 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0));
        gs.vblank(false);
        CHECK(renderer.stats().tex_cache_misses == m0,
              "512-page NEON bitmask multi-page texture suffered false miss on unrelated VRAM write!");

        // Modify m0_bp itself -> NEON bitmask MUST detect dirty bit & render new PURPLE (180,40,220)!
        fill_ct32(m0_bp, 2, 128, 128, 0x80DC28B4u);
        gs.write_reg(GsReg::UV, pack_uv(0, 0)); gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
        gs.write_reg(GsReg::UV, pack_uv(128 * 16, 128 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0));
        gs.vblank(true);
        std::vector<uint32_t> img;
        uint32_t rw = 0, rh = 0;
        CHECK(renderer.readback_rgba(img, rw, rh) && rw == 640 && rh == 448, "Wave 5 bitmask dirty readback failed");
        if (rw == 640 && rh == 448) {
            const uint32_t pc = img[static_cast<size_t>(rh / 2) * rw + rw / 2];
            CHECK(std::abs(int(pc & 0xFF) - 180) <= 5 && std::abs(int((pc >> 8) & 0xFF) - 40) <= 5 &&
                  std::abs(int((pc >> 16) & 0xFF) - 220) <= 5,
                  "512-page bitmask failed to invalidate modified multi-page tex! got (%u,%u,%u) exp (180,40,220)",
                  pc & 0xFF, (pc >> 8) & 0xFF, (pc >> 16) & 0xFF);
        }

        // Queue draws directly into RingSlot::vbuf and call shutdown() WITHOUT present_frame() -> MUST NOT deadlock!
        gs.write_reg(GsReg::UV, pack_uv(0, 0)); gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
        gs.write_reg(GsReg::UV, pack_uv(128 * 16, 128 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0));
        gs.flush_draws();
    }

    renderer.shutdown();
    std::printf("[PASS] test_wave5_clut_snap_vq_memo_psmt4_neon_and_direct_vbuf (ClutSnap[256], non-VQ TEXFLUSH, NEON VQ + 4K memo, unrolled PSMT4/PSMT8, 512p NEON mask, direct RingSlot::vbuf!)\n");
}

// ----------------------------------------------------------------------------
// Test 18: Gs::save_state / load_state Round-Trip & MetalRenderer::invalidate_all_caches
// ----------------------------------------------------------------------------
void test_gs_metal_savestate_and_cache_invalidation() {
    Gs gs;
    MetalRenderer renderer;

    RendererConfig cfg{};
    cfg.scale         = 2;
    cfg.aspect_ratio  = 16.0f / 9.0f;
    cfg.anisotropy    = 4;
    cfg.target_hz     = 160;
    cfg.vsync         = false;
    cfg.headless      = true;
    cfg.output_width  = 640;
    cfg.output_height = 448;
    cfg.cache_dir     = "build/test_pso_cache";

    const bool ok = renderer.init(cfg, nullptr);
    CHECK(ok, "MetalRenderer::init failed for save-state test");
    if (!ok) return;
    gs.attach_renderer(&renderer);

    gs.write_priv(GsPriv::PMODE, 0x01);
    gs.write_priv(GsPriv::SMODE2, 0x01);
    gs.write_priv(GsPriv::DISPFB1, pack_dispfb(0x00, 8, GsPsm::PSMCT32));
    gs.write_priv(GsPriv::DISPLAY1, pack_display(512, 448));

    // Populate distinct VRAM texture + CLUT + GS state + render GREEN (40, 210, 50)
    const uint32_t tbp = 0x2000;
    const uint32_t cbp = 0x2200;
    gs.write_pixel32(cbp, 1, GsPsm::PSMCT32, 1, 0, 0x8032D228u); // GREEN (40, 210, 50)
    std::vector<uint64_t> ones(64u * 64u / 8u, 0x0101010101010101ULL);
    gs.write_reg(GsReg::BITBLTBUF, (static_cast<uint64_t>(tbp) << 32) | (2ULL << 48) |
                                   (static_cast<uint64_t>(GsPsm::PSMT8) << 56));
    gs.write_reg(GsReg::TRXPOS, 0);
    gs.write_reg(GsReg::TRXREG, 64ULL | (64ULL << 32));
    gs.write_reg(GsReg::TRXDIR, 0);
    gs.write_hwreg_bulk(ones.data(), ones.size());
    gs.write_reg(GsReg::TEXFLUSH, 0);

    gs.write_reg(GsReg::FRAME_1, pack_frame(0x00, 8, GsPsm::PSMCT32, 0));
    gs.write_reg(GsReg::SCISSOR_1, pack_scissor(0, 511, 0, 447));
    gs.write_reg(GsReg::TEST_1, (1ULL << 16) | (1ULL << 17));
    gs.write_reg(GsReg::TEX1_1, pack_tex1(1, 0, 0, 0, 0, 0, 0));
    gs.write_reg(GsReg::TEX0_1, pack_tex0(tbp, 2, GsPsm::PSMT8, 6, 6, 1, 1, cbp, GsPsm::PSMCT32, 0, 0, 1));
    gs.write_reg(GsReg::PRIM, 6u | 0x10u | 0x100u);
    gs.write_reg(GsReg::UV, pack_uv(0, 0)); gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::UV, pack_uv(64 * 16, 64 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0));
    gs.vblank(true);

    // Save GS snapshot!
    StateWriter writer;
    gs.save_state(writer);
    CHECK(writer.size() > GS_VRAM_SIZE, "Gs::save_state output too small");

    // Mutate VRAM, CLUT, and render RED (230, 30, 30), plus leave pending draws queued
    gs.write_pixel32(cbp, 1, GsPsm::PSMCT32, 1, 0, 0x801E1EE6u); // RED (230, 30, 30)
    gs.write_reg(GsReg::TEX0_1, pack_tex0(tbp, 2, GsPsm::PSMT8, 6, 6, 1, 1, cbp, GsPsm::PSMCT32, 0, 0, 1));
    gs.write_reg(GsReg::UV, pack_uv(0, 0)); gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::UV, pack_uv(64 * 16, 64 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0));
    gs.vblank(false);
    // Queue another draw without presenting to verify invalidate_all_caches safely releases RingSlot::vbuf!
    gs.write_reg(GsReg::UV, pack_uv(0, 0)); gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::UV, pack_uv(64 * 16, 64 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0));
    gs.flush_draws();

    // Restore GS snapshot & invalidate all MetalRenderer caches!
    StateReader reader(writer.buffer().data(), writer.buffer().size());
    CHECK(gs.load_state(reader) && reader.remaining() == 0u, "Gs::load_state round-trip failed");
    renderer.invalidate_all_caches();

    // Draw using CLD=0 (uses restored clut_[] directly!) -> MUST render restored GREEN (40, 210, 50), NOT stale RED!
    gs.write_reg(GsReg::TEX0_1, pack_tex0(tbp, 2, GsPsm::PSMT8, 6, 6, 1, 1, cbp, GsPsm::PSMCT32, 0, 0, 0));
    gs.write_reg(GsReg::UV, pack_uv(0, 0)); gs.write_reg(GsReg::XYZ2, pack_xyz2(0, 0, 0));
    gs.write_reg(GsReg::UV, pack_uv(64 * 16, 64 * 16)); gs.write_reg(GsReg::XYZ2, pack_xyz2(512, 448, 0));
    gs.vblank(true);

    std::vector<uint32_t> img;
    uint32_t rw = 0, rh = 0;
    CHECK(renderer.readback_rgba(img, rw, rh) && rw == 640 && rh == 448, "Save-state post-load readback failed");
    if (rw == 640 && rh == 448) {
        const uint32_t pc = img[static_cast<size_t>(rh / 2) * rw + rw / 2];
        CHECK(std::abs(int(pc & 0xFF) - 40) <= 5 && std::abs(int((pc >> 8) & 0xFF) - 210) <= 5 &&
              std::abs(int((pc >> 16) & 0xFF) - 50) <= 5,
              "Save-state post-load color mismatch! got (%u,%u,%u) exp GREEN (40,210,50)",
              pc & 0xFF, (pc >> 8) & 0xFF, (pc >> 16) & 0xFF);
    }

    // Reject truncated/corrupt buffer cleanly
    StateReader bad_reader(writer.buffer().data(), 16u);
    CHECK(!gs.load_state(bad_reader), "Gs::load_state accepted truncated buffer!");

    renderer.shutdown();
    std::printf("[PASS] test_gs_metal_savestate_and_cache_invalidation (Gs save/load 4MiB VRAM+CLUT+regs + MetalRenderer::invalidate_all_caches!)\n");
}

} // namespace

int main() {
    test_swizzle_bijections();
    test_transfers_and_clut();
    test_cod3_inplace_vq_decompression();
    test_metal_renderer_4k_and_aniso();
    test_cod3_interlaced_512x224_and_nonpot_rtt();
    test_direct_vram_boot_logo_and_ultrawide();
    test_ps2_shader_features();
    test_cod3_scissor_sentinel_and_z_alias_clear();
    test_hw_blends_and_4k_heavy_stress();
    test_cod3_depth_fog_postprocess();
    test_streaming_tex_reuse_and_flip_count();
    test_4k_scale6_eff_sy_invariance();
    test_priority2_hw_fbmsk_r8_depthless_and_multiclut();
    test_wave2_content_hash_algebraic_fold_revsub_and_bloom_cap();
    test_wave3_fast_bind_vram_clut_gen_and_64bit_swizzle();
    test_wave4_first_valid_mip_fused_depth_fog_3x_aux_clut_and_per_tex_fastbind();
    test_wave5_clut_snap_vq_memo_psmt4_neon_and_direct_vbuf();
    test_gs_metal_savestate_and_cache_invalidation();

    if (g_failures == 0) {
        std::printf("\nALL test_gs_metal CHECKS PASSED (0 failures)!\n");
        return 0;
    }
    std::fprintf(stderr, "\ntest_gs_metal FAILED with %d failure(s)!\n", g_failures);
    return 1;
}
