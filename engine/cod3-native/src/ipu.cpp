#include "cod3/kernel_iop.hpp"
#include "cod3/dmac_vif_gif.hpp"
#include "cod3/savestate.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <deque>
#include <vector>

namespace cod3 {

namespace {

// Standard MPEG-2 scan orders (0 = zig-zag, 1 = alternate)
constexpr uint8_t kScanOrder[2][64] = {
    {
         0,  1,  8, 16,  9,  2,  3, 10,
        17, 24, 32, 25, 18, 11,  4,  5,
        12, 19, 26, 33, 40, 48, 41, 34,
        27, 20, 13,  6,  7, 14, 21, 28,
        35, 42, 49, 56, 57, 50, 43, 36,
        29, 22, 15, 23, 30, 37, 44, 51,
        58, 59, 52, 45, 38, 31, 39, 46,
        53, 60, 61, 54, 47, 55, 62, 63
    },
    {
         0,  8, 16, 24,  1,  9,  2, 10,
        17, 25, 32, 40, 48, 56, 57, 49,
        41, 33, 26, 18,  3, 11,  4, 12,
        19, 27, 34, 42, 50, 58, 35, 43,
        51, 59, 20, 28,  5, 13,  6, 14,
        21, 29, 36, 44, 52, 60, 37, 45,
        53, 61, 22, 30,  7, 15, 23, 31,
        38, 46, 54, 62, 39, 47, 55, 63
    }
};

// Default MPEG-2 Intra quantization matrix
constexpr uint8_t kDefaultIntraIq[64] = {
     8, 16, 19, 22, 26, 27, 29, 34,
    16, 16, 22, 24, 27, 29, 34, 37,
    19, 22, 26, 27, 29, 34, 34, 38,
    22, 22, 26, 27, 29, 34, 37, 40,
    22, 26, 27, 29, 32, 35, 40, 48,
    26, 27, 29, 32, 35, 40, 48, 58,
    26, 27, 29, 34, 38, 46, 56, 69,
    27, 29, 35, 38, 46, 56, 69, 83
};

// Non-linear quantizer scale table (ISO/IEC 13818-2 Table 7-6)
constexpr uint8_t kNonLinearQScale[32] = {
    0, 1, 2, 3, 4, 5, 6, 7, 8, 10, 12, 14, 16, 18, 20, 22,
    24, 28, 32, 36, 40, 44, 48, 52, 56, 64, 72, 80, 88, 96, 104, 112
};

// 4x4 PS2 IPU dither matrix
constexpr int8_t kDitherMatrix[4][4] = {
    { -4,  0, -3,  1 },
    {  2, -2,  3, -1 },
    { -3,  1, -4,  0 },
    {  3, -1,  2, -2 }
};

struct VlcEntry {
    uint16_t code;
    uint8_t  bits;
    int16_t  val;
};

// MPEG-2 Macroblock Address Increment (Table B.1)
constexpr VlcEntry kMbaiTable[] = {
    {0x01, 1, 1}, {0x03, 3, 2}, {0x02, 3, 3}, {0x03, 4, 4}, {0x02, 4, 5},
    {0x03, 5, 6}, {0x02, 5, 7}, {0x07, 7, 8}, {0x06, 7, 9}, {0x0B, 8, 10},
    {0x0A, 8, 11}, {0x09, 8, 12}, {0x08, 8, 13}, {0x07, 8, 14}, {0x06, 8, 15},
    {0x17, 10, 16}, {0x16, 10, 17}, {0x15, 10, 18}, {0x14, 10, 19}, {0x13, 10, 20},
    {0x12, 10, 21}, {0x23, 11, 22}, {0x22, 11, 23}, {0x21, 11, 24}, {0x20, 11, 25},
    {0x1F, 11, 26}, {0x1E, 11, 27}, {0x1D, 11, 28}, {0x1C, 11, 29}, {0x1B, 11, 30},
    {0x1A, 11, 31}, {0x19, 11, 32}, {0x18, 11, 33},
    {0x08, 11, 35}, // Escape (+33)
    {0x0F, 11, 34}, // Macroblock stuffing (MPEG-1)
};

// MPEG-2 I-Picture MB Type (Table B.2) -> PS2 VDEC bitmask
constexpr VlcEntry kMbtITable[] = {
    {0x01, 1, 0x01}, // Intra
    {0x01, 2, 0x11}, // Intra + Quant
};

// MPEG-2 P-Picture MB Type (Table B.3)
constexpr VlcEntry kMbtPTable[] = {
    {0x01, 1, 0x0A}, // MC + Coded
    {0x01, 2, 0x02}, // Coded only
    {0x01, 3, 0x08}, // MC only
    {0x03, 5, 0x01}, // Intra
    {0x02, 5, 0x1A}, // MC + Coded + Quant
    {0x01, 5, 0x12}, // Coded + Quant
    {0x01, 6, 0x11}, // Intra + Quant
};

// MPEG-2 B-Picture MB Type (Table B.4)
constexpr VlcEntry kMbtBTable[] = {
    {0x02, 2, 0x0C}, // Interpolated MC
    {0x03, 2, 0x0E}, // Interpolated MC + Coded
    {0x02, 3, 0x04}, // Backward MC
    {0x03, 3, 0x06}, // Backward MC + Coded
    {0x02, 4, 0x08}, // Forward MC
    {0x03, 4, 0x0A}, // Forward MC + Coded
    {0x03, 5, 0x01}, // Intra
    {0x02, 5, 0x1E}, // Interp + Coded + Quant
    {0x03, 6, 0x1A}, // Forward + Coded + Quant
    {0x02, 6, 0x16}, // Backward + Coded + Quant
    {0x01, 6, 0x11}, // Intra + Quant
};

// MPEG-2 Coded Block Pattern (Table B.9, complete 64 entries)
constexpr VlcEntry kCbpTable[] = {
    {0x07, 3, 60}, {0x0D, 4, 4},  {0x0C, 4, 8},  {0x0B, 4, 16}, {0x0A, 4, 32},
    {0x13, 5, 12}, {0x12, 5, 48}, {0x11, 5, 20}, {0x10, 5, 40}, {0x0F, 5, 28},
    {0x0E, 5, 44}, {0x0D, 5, 52}, {0x0C, 5, 56}, {0x0B, 5, 1},  {0x0A, 5, 61},
    {0x09, 5, 2},  {0x08, 5, 62}, {0x0F, 6, 24}, {0x0E, 6, 36}, {0x0D, 6, 3},
    {0x0C, 6, 63}, {0x17, 7, 5},  {0x16, 7, 9},  {0x15, 7, 17}, {0x14, 7, 33},
    {0x13, 7, 6},  {0x12, 7, 10}, {0x11, 7, 18}, {0x10, 7, 34}, {0x1F, 8, 7},
    {0x1E, 8, 11}, {0x1D, 8, 19}, {0x1C, 8, 35}, {0x1B, 8, 13}, {0x1A, 8, 49},
    {0x19, 8, 21}, {0x18, 8, 41}, {0x17, 8, 14}, {0x16, 8, 50}, {0x15, 8, 22},
    {0x14, 8, 42}, {0x13, 8, 15}, {0x12, 8, 51}, {0x11, 8, 23}, {0x10, 8, 43},
    {0x0F, 8, 25}, {0x0E, 8, 37}, {0x0D, 8, 26}, {0x0C, 8, 38}, {0x0B, 8, 29},
    {0x0A, 8, 45}, {0x09, 8, 53}, {0x08, 8, 57}, {0x07, 8, 30}, {0x06, 8, 46},
    {0x05, 8, 54}, {0x04, 8, 58}, {0x07, 9, 31}, {0x06, 9, 47}, {0x05, 9, 55},
    {0x04, 9, 59}, {0x03, 9, 27}, {0x02, 9, 39}, {0x01, 9, 0},
};

// MPEG-2 Motion Code (ISO/IEC 13818-2 Table B.10)
constexpr VlcEntry kMotionCodeTable[] = {
    {0x01, 1, 0},
    {0x02, 3, 1},   {0x03, 3, -1},
    {0x02, 4, 2},   {0x03, 4, -2},
    {0x02, 5, 3},   {0x03, 5, -3},
    {0x06, 7, 4},   {0x07, 7, -4},
    {0x0A, 8, 5},   {0x0B, 8, -5},
    {0x08, 8, 6},   {0x09, 8, -6},
    {0x06, 8, 7},   {0x07, 8, -7},
    {0x16, 10, 8},  {0x17, 10, -8},
    {0x14, 10, 9},  {0x15, 10, -9},
    {0x12, 10, 10}, {0x13, 10, -10},
    {0x22, 11, 11}, {0x23, 11, -11},
    {0x20, 11, 12}, {0x21, 11, -12},
    {0x1E, 11, 13}, {0x1F, 11, -13},
    {0x1C, 11, 14}, {0x1D, 11, -14},
    {0x1A, 11, 15}, {0x1B, 11, -15},
    {0x18, 11, 16}, {0x19, 11, -16},
};

// MPEG-2 DMV (Table B.11)
constexpr VlcEntry kDmvTable[] = {
    {0x00, 1, 0}, {0x02, 2, 1}, {0x03, 2, -1}
};

// MPEG-2 DC Luminance Size (Table B.12)
constexpr VlcEntry kDcLumTable[] = {
    {0x04, 3, 0}, {0x00, 2, 1}, {0x01, 2, 2}, {0x05, 3, 3},
    {0x06, 3, 4}, {0x0E, 4, 5}, {0x1E, 5, 6}, {0x3E, 6, 7},
    {0x7E, 7, 8}, {0xFE, 8, 9}, {0x1FE, 9, 10}, {0x1FF, 9, 11}
};

// MPEG-2 DC Chrominance Size (Table B.13)
constexpr VlcEntry kDcChrTable[] = {
    {0x00, 2, 0}, {0x01, 2, 1}, {0x02, 2, 2}, {0x06, 3, 3},
    {0x0E, 4, 4}, {0x1E, 5, 5}, {0x3E, 6, 6}, {0x7E, 7, 7},
    {0xFE, 8, 8}, {0x1FE, 9, 9}, {0x3FE, 10, 10}, {0x3FF, 10, 11}
};

struct RunLevel {
    uint16_t code;
    uint8_t  bits;
    uint8_t  run;
    int16_t  level; // 0 = EOB, -1 = ESCAPE
};

// Full MPEG-2 AC DCT Table B.14 (complete 114 entries)
constexpr RunLevel kDctB14[] = {
    {0x02, 2, 0, 0},    // EOB
    {0x03, 2, 0, 1},
    {0x03, 3, 1, 1},
    {0x04, 4, 0, 2}, {0x05, 4, 2, 1},
    {0x05, 5, 0, 3}, {0x06, 5, 4, 1}, {0x07, 5, 3, 1},
    {0x01, 6, 0, -1},   // ESCAPE
    {0x04, 6, 7, 1}, {0x05, 6, 6, 1}, {0x06, 6, 1, 2}, {0x07, 6, 5, 1},
    {0x04, 7, 2, 2}, {0x05, 7, 9, 1}, {0x06, 7, 0, 4}, {0x07, 7, 8, 1},
    {0x20, 8, 13, 1}, {0x21, 8, 0, 6}, {0x22, 8, 12, 1}, {0x23, 8, 11, 1},
    {0x24, 8, 3, 2}, {0x25, 8, 1, 3}, {0x26, 8, 0, 5}, {0x27, 8, 10, 1},
    {0x08, 10, 16, 1}, {0x09, 10, 5, 2}, {0x0A, 10, 0, 7}, {0x0B, 10, 2, 3},
    {0x0C, 10, 1, 4}, {0x0D, 10, 15, 1}, {0x0E, 10, 14, 1}, {0x0F, 10, 4, 2},
    {0x10, 12, 0, 11}, {0x11, 12, 8, 2}, {0x12, 12, 4, 3}, {0x13, 12, 0, 10},
    {0x14, 12, 2, 4}, {0x15, 12, 7, 2}, {0x16, 12, 21, 1}, {0x17, 12, 20, 1},
    {0x18, 12, 0, 9}, {0x19, 12, 19, 1}, {0x1A, 12, 18, 1}, {0x1B, 12, 1, 5},
    {0x1C, 12, 3, 3}, {0x1D, 12, 0, 8}, {0x1E, 12, 6, 2}, {0x1F, 12, 17, 1},
    {0x10, 13, 10, 2}, {0x11, 13, 9, 2}, {0x12, 13, 5, 3}, {0x13, 13, 3, 4},
    {0x14, 13, 2, 5}, {0x15, 13, 1, 7}, {0x16, 13, 1, 6}, {0x17, 13, 0, 15},
    {0x18, 13, 0, 14}, {0x19, 13, 0, 13}, {0x1A, 13, 0, 12}, {0x1B, 13, 26, 1},
    {0x1C, 13, 25, 1}, {0x1D, 13, 24, 1}, {0x1E, 13, 23, 1}, {0x1F, 13, 22, 1},
    {0x10, 14, 0, 31}, {0x11, 14, 0, 30}, {0x12, 14, 0, 29}, {0x13, 14, 0, 28},
    {0x14, 14, 0, 27}, {0x15, 14, 0, 26}, {0x16, 14, 0, 25}, {0x17, 14, 0, 24},
    {0x18, 14, 0, 23}, {0x19, 14, 0, 22}, {0x1A, 14, 0, 21}, {0x1B, 14, 0, 20},
    {0x1C, 14, 0, 19}, {0x1D, 14, 0, 18}, {0x1E, 14, 0, 17}, {0x1F, 14, 0, 16},
    {0x10, 15, 0, 40}, {0x11, 15, 0, 39}, {0x12, 15, 0, 38}, {0x13, 15, 0, 37},
    {0x14, 15, 0, 36}, {0x15, 15, 0, 35}, {0x16, 15, 0, 34}, {0x17, 15, 0, 33},
    {0x18, 15, 0, 32}, {0x19, 15, 1, 14}, {0x1A, 15, 1, 13}, {0x1B, 15, 1, 12},
    {0x1C, 15, 1, 11}, {0x1D, 15, 1, 10}, {0x1E, 15, 1, 9}, {0x1F, 15, 1, 8},
    {0x10, 16, 1, 18}, {0x11, 16, 1, 17}, {0x12, 16, 1, 16}, {0x13, 16, 1, 15},
    {0x14, 16, 6, 3}, {0x15, 16, 16, 2}, {0x16, 16, 15, 2}, {0x17, 16, 14, 2},
    {0x18, 16, 13, 2}, {0x19, 16, 12, 2}, {0x1A, 16, 11, 2}, {0x1B, 16, 31, 1},
    {0x1C, 16, 30, 1}, {0x1D, 16, 29, 1}, {0x1E, 16, 28, 1}, {0x1F, 16, 27, 1},
};

// Exact ISO/IEC 13818-2 MPEG-2 Intra AC DCT Table B.15 (all 113 events, prefix-free)
constexpr RunLevel kDctB15[] = {
    // 2 bits (+s)
    {0x02, 2, 0, 1},
    // 3 bits (+s)
    {0x02, 3, 1, 1}, {0x06, 3, 0, 2},
    // 4 bits
    {0x06, 4, 0, 0},    // EOB (0110, no sign bit)
    {0x07, 4, 0, 3},
    // 5 bits (+s)
    {0x05, 5, 2, 1}, {0x06, 5, 1, 2}, {0x07, 5, 3, 1},
    {0x1C, 5, 0, 4}, {0x1D, 5, 0, 5},
    // 6 bits
    {0x01, 6, 0, -1},   // ESCAPE (000001, no sign bit)
    {0x04, 6, 0, 7}, {0x05, 6, 0, 6}, {0x06, 6, 4, 1}, {0x07, 6, 5, 1},
    // 7 bits (+s)
    {0x04, 7, 7, 1}, {0x05, 7, 8, 1}, {0x06, 7, 6, 1}, {0x07, 7, 2, 2},
    {0x78, 7, 9, 1}, {0x79, 7, 1, 3}, {0x7A, 7, 10, 1}, {0x7B, 7, 0, 8}, {0x7C, 7, 0, 9},
    // 8 bits (+s)
    {0x20, 8, 1, 5}, {0x21, 8, 11, 1}, {0x22, 8, 0, 11}, {0x23, 8, 0, 10},
    {0x24, 8, 13, 1}, {0x25, 8, 12, 1}, {0x26, 8, 3, 2}, {0x27, 8, 1, 4},
    {0xFA, 8, 0, 12}, {0xFB, 8, 0, 13}, {0xFC, 8, 2, 3}, {0xFD, 8, 4, 2},
    {0xFE, 8, 0, 14}, {0xFF, 8, 0, 15},
    // 9 bits (+s)
    {0x04, 9, 5, 2}, {0x05, 9, 14, 1}, {0x07, 9, 15, 1},
    // 10 bits (+s)
    {0x0C, 10, 2, 4}, {0x0D, 10, 16, 1},
    // 12 bits (+s)
    {0x11, 12, 8, 2}, {0x12, 12, 4, 3}, {0x15, 12, 7, 2}, {0x16, 12, 21, 1},
    {0x17, 12, 20, 1}, {0x19, 12, 19, 1}, {0x1A, 12, 18, 1}, {0x1C, 12, 3, 3},
    {0x1E, 12, 6, 2}, {0x1F, 12, 17, 1},
    // 13 bits (+s)
    {0x10, 13, 10, 2}, {0x11, 13, 9, 2}, {0x12, 13, 5, 3}, {0x13, 13, 3, 4},
    {0x14, 13, 2, 5}, {0x15, 13, 1, 7}, {0x16, 13, 1, 6}, {0x1B, 13, 26, 1},
    {0x1C, 13, 25, 1}, {0x1D, 13, 24, 1}, {0x1E, 13, 23, 1}, {0x1F, 13, 22, 1},
    // 14 bits (+s)
    {0x10, 14, 0, 31}, {0x11, 14, 0, 30}, {0x12, 14, 0, 29}, {0x13, 14, 0, 28},
    {0x14, 14, 0, 27}, {0x15, 14, 0, 26}, {0x16, 14, 0, 25}, {0x17, 14, 0, 24},
    {0x18, 14, 0, 23}, {0x19, 14, 0, 22}, {0x1A, 14, 0, 21}, {0x1B, 14, 0, 20},
    {0x1C, 14, 0, 19}, {0x1D, 14, 0, 18}, {0x1E, 14, 0, 17}, {0x1F, 14, 0, 16},
    // 15 bits (+s)
    {0x10, 15, 0, 40}, {0x11, 15, 0, 39}, {0x12, 15, 0, 38}, {0x13, 15, 0, 37},
    {0x14, 15, 0, 36}, {0x15, 15, 0, 35}, {0x16, 15, 0, 34}, {0x17, 15, 0, 33},
    {0x18, 15, 0, 32}, {0x19, 15, 1, 14}, {0x1A, 15, 1, 13}, {0x1B, 15, 1, 12},
    {0x1C, 15, 1, 11}, {0x1D, 15, 1, 10}, {0x1E, 15, 1, 9}, {0x1F, 15, 1, 8},
    // 16 bits (+s)
    {0x10, 16, 1, 18}, {0x11, 16, 1, 17}, {0x12, 16, 1, 16}, {0x13, 16, 1, 15},
    {0x14, 16, 6, 3}, {0x15, 16, 16, 2}, {0x16, 16, 15, 2}, {0x17, 16, 14, 2},
    {0x18, 16, 13, 2}, {0x19, 16, 12, 2}, {0x1A, 16, 11, 2}, {0x1B, 16, 31, 1},
    {0x1C, 16, 30, 1}, {0x1D, 16, 29, 1}, {0x1E, 16, 28, 1}, {0x1F, 16, 27, 1},
};

enum class DecodeStatus : uint8_t {
    Ok           = 0,
    NeedMoreData = 1,
    Error        = 2,
};

// Exact separable 2D 8x8 IEEE 1180-compatible IDCT
void idct_8x8(const int16_t in[64], int16_t out[64]) noexcept {
    static double cos_tbl[8][8];
    static bool tbl_init = false;
    if (!tbl_init) {
        constexpr double kPi = 3.14159265358979323846;
        for (int u = 0; u < 8; ++u) {
            const double cu = (u == 0) ? (1.0 / std::sqrt(2.0)) : 1.0;
            for (int x = 0; x < 8; ++x) {
                cos_tbl[u][x] = 0.5 * cu * std::cos(((2.0 * x + 1.0) * u * kPi) / 16.0);
            }
        }
        tbl_init = true;
    }

    double tmp[64];
    for (int y = 0; y < 8; ++y) {
        for (int x = 0; x < 8; ++x) {
            double sum = 0.0;
            for (int u = 0; u < 8; ++u) {
                const int16_t c = in[y * 8 + u];
                if (c != 0) sum += static_cast<double>(c) * cos_tbl[u][x];
            }
            tmp[y * 8 + x] = sum;
        }
    }
    for (int x = 0; x < 8; ++x) {
        for (int y = 0; y < 8; ++y) {
            double sum = 0.0;
            for (int v = 0; v < 8; ++v) {
                sum += tmp[v * 8 + x] * cos_tbl[v][y];
            }
            const int32_t val = static_cast<int32_t>(std::lround(sum));
            out[y * 8 + x] = static_cast<int16_t>(std::clamp(val, -256, 255));
        }
    }
}

inline uint8_t clamp_u8(int32_t v) noexcept {
    if (v < 0) return 0;
    if (v > 255) return 255;
    return static_cast<uint8_t>(v);
}

// Convert a single 16x16 4:2:0 YCbCr macroblock (256 Y, 64 Cb, 64 Cr) to RGBA32 (64 qwords) or RGB16 (32 qwords)
void csc_macroblock(const uint8_t* y_plane, const uint8_t* cb_plane, const uint8_t* cr_plane,
                    bool rgb16, bool dither, uint16_t th0, uint16_t th1,
                    std::vector<QWord>& out_qwords) {
    uint8_t rgba[256 * 4];
    for (int py = 0; py < 16; ++py) {
        for (int px = 0; px < 16; ++px) {
            const int32_t Y  = y_plane[py * 16 + px];
            const int32_t Cb = cb_plane[(py >> 1) * 8 + (px >> 1)] - 128;
            const int32_t Cr = cr_plane[(py >> 1) * 8 + (px >> 1)] - 128;

            const int32_t y_scaled = 298 * (Y - 16);
            int32_t r = (y_scaled + 409 * Cr + 128) >> 8;
            int32_t g = (y_scaled - 100 * Cb - 208 * Cr + 128) >> 8;
            int32_t b = (y_scaled + 516 * Cb + 128) >> 8;

            if (dither && rgb16) {
                const int32_t d = kDitherMatrix[py & 3][px & 3];
                r += d; g += d; b += d;
            }

            const uint8_t ru = clamp_u8(r);
            const uint8_t gu = clamp_u8(g);
            const uint8_t bu = clamp_u8(b);
            uint8_t au = 0x80u;
            if (ru < th0 && gu < th0 && bu < th0) {
                au = 0x00u;
            } else if (ru < th1 && gu < th1 && bu < th1) {
                au = 0x40u;
            }

            const size_t idx = static_cast<size_t>((py * 16 + px) * 4);
            rgba[idx + 0] = ru;
            rgba[idx + 1] = gu;
            rgba[idx + 2] = bu;
            rgba[idx + 3] = au;
        }
    }

    if (!rgb16) {
        for (size_t q = 0; q < 64; ++q) {
            QWord qw{};
            std::memcpy(qw.u8, rgba + q * 16, 16);
            out_qwords.push_back(qw);
        }
    } else {
        uint16_t pix16[256];
        for (size_t i = 0; i < 256; ++i) {
            const uint16_t r5 = static_cast<uint16_t>(rgba[i * 4 + 0] >> 3);
            const uint16_t g5 = static_cast<uint16_t>(rgba[i * 4 + 1] >> 3);
            const uint16_t b5 = static_cast<uint16_t>(rgba[i * 4 + 2] >> 3);
            const uint16_t a1 = (rgba[i * 4 + 3] >= 0x40u) ? 1u : 0u;
            pix16[i] = static_cast<uint16_t>(r5 | (g5 << 5) | (b5 << 10) | (a1 << 15));
        }
        for (size_t q = 0; q < 32; ++q) {
            QWord qw{};
            std::memcpy(qw.u8, reinterpret_cast<const uint8_t*>(pix16) + q * 16, 16);
            out_qwords.push_back(qw);
        }
    }
}

} // namespace

struct Ipu::Impl {
    // PS2 EE Manual §7.2.4 exact qword bitstream FIFO:
    // Each 128-bit qword stores stream bytes in straight big-endian order p[0]..p[15] (bit 0 = p[0] MSB).
    // bp (0..127) is the exact bit offset consumed from in_qwords.front().
    // Total capacity = FP (2 internal qwords) + IFC (8 FIFO qwords) = 10 qwords.
    std::deque<QWord> in_qwords;
    uint32_t          bp              = 0; // 0..127 within in_qwords.front()
    uint32_t          pending_bclr_bp = 0; // 0..127 deferred skip after BCLR on empty FIFO
    std::deque<QWord> out_fifo;

    // Registers
    uint64_t cmd_result  = 0;
    uint32_t ctrl        = 0;
    uint16_t th0         = 0;
    uint16_t th1         = 0;
    bool     busy        = false;
    bool     irq_pending = false;

    // Active suspended command (for 10-qword streaming TO_IPU DMA resumption!)
    uint32_t active_cmd_word    = 0;
    uint32_t active_mb_rem      = 0;
    uint8_t  active_opcode      = 0xFF;
    bool     active_fb_done     = false;
    bool     active_mb_init     = false;
    uint8_t  active_mb_cbp      = 0x3Fu;
    int      active_mb_blk      = 0;
    bool     active_blk_dc_done = false;
    int      active_blk_k       = 0;
    int      active_blk_iter    = 0;
    int16_t  active_blk_coeff[64]     = {};
    int16_t  active_mb_blocks[6][64]  = {};
    uint8_t  active_raw_buf[1024]     = {};
    size_t   active_raw_pos           = 0;
    bool     active_raw_aligned       = false;

    // Quantization & VQ tables
    std::array<uint8_t, 64>  iq_intra{};
    std::array<uint8_t, 64>  iq_non_intra{};
    std::array<uint16_t, 16> vq_clut{};

    // MPEG-2 DC predictors (Y, Cb, Cr)
    int32_t dc_pred[3] = { 128, 128, 128 };

    void clear_active_block() noexcept {
        active_blk_dc_done = false;
        active_blk_k = 0;
        active_blk_iter = 0;
        std::memset(active_blk_coeff, 0, sizeof(active_blk_coeff));
    }

    void clear_active_cmd() noexcept {
        active_fb_done = false;
        active_mb_init = false;
        active_mb_cbp = 0x3Fu;
        active_mb_blk = 0;
        active_raw_pos = 0;
        active_raw_aligned = false;
        std::memset(active_mb_blocks, 0, sizeof(active_mb_blocks));
        clear_active_block();
    }

    void reset() {
        in_qwords.clear();
        bp = 0;
        pending_bclr_bp = 0;
        out_fifo.clear();
        cmd_result = 0;
        ctrl = 0;
        th0 = 0;
        th1 = 0;
        busy = false;
        irq_pending = false;
        active_cmd_word = 0;
        active_mb_rem = 0;
        active_opcode = 0xFF;
        clear_active_cmd();
        std::memcpy(iq_intra.data(), kDefaultIntraIq, 64);
        iq_non_intra.fill(16);
        vq_clut.fill(0);
        dc_pred[0] = dc_pred[1] = dc_pred[2] = 128;
    }

    size_t bits_available() const noexcept {
        if (in_qwords.empty()) return 0;
        const size_t total = in_qwords.size() * 128u;
        return (bp < total) ? (total - bp) : 0u;
    }

    uint32_t fp_count() const noexcept {
        return static_cast<uint32_t>(std::min<size_t>(in_qwords.size(), 2u));
    }

    uint32_t ifc_count() const noexcept {
        const size_t n = in_qwords.size();
        if (n <= 2u) return 0u;
        return static_cast<uint32_t>(std::min<size_t>(n - 2u, 8u));
    }

    uint32_t peek_bits(uint32_t n) const noexcept {
        if (n == 0 || in_qwords.empty()) return 0;
        uint32_t val = 0;
        size_t q_idx = 0;
        uint32_t bit_in_q = bp;
        for (uint32_t i = 0; i < n; ++i) {
            val <<= 1;
            if (q_idx < in_qwords.size()) {
                const uint8_t b = in_qwords[q_idx].u8[bit_in_q >> 3];
                val |= (b >> (7u - (bit_in_q & 7u))) & 1u;
            }
            bit_in_q++;
            if (bit_in_q == 128u) {
                bit_in_q = 0;
                q_idx++;
            }
        }
        return val;
    }

    void drop_bits(uint32_t n) noexcept {
        if (n == 0) return;
        if (in_qwords.empty()) {
            pending_bclr_bp = std::min<uint32_t>(127u, pending_bclr_bp + n);
            return;
        }
        uint32_t total = bp + n;
        while (total >= 128u && !in_qwords.empty()) {
            in_qwords.pop_front();
            total -= 128u;
        }
        bp = in_qwords.empty() ? 0u : total;
    }

    uint32_t read_bits(uint32_t n) noexcept {
        const uint32_t v = peek_bits(n);
        drop_bits(n);
        return v;
    }

    void update_scd_flag() noexcept {
        if (bits_available() >= 24 && peek_bits(24) == 0x000001u) {
            ctrl |= (1u << 15);
        } else {
            ctrl &= ~(1u << 15);
        }
    }

    // Incrementally pop up to `max_bytes` aligned bytes into dst (for 10-qword streaming SETVQ/CSC/PACK)
    size_t pop_raw_bytes_partial(uint8_t* dst, size_t max_bytes) noexcept {
        if (!active_raw_aligned) {
            const uint32_t pad = (8u - (bp & 7u)) & 7u;
            if (pad > 0) {
                if (bits_available() < pad) return 0;
                drop_bits(pad);
            }
            active_raw_aligned = true;
        }
        const size_t avail_bytes = bits_available() >> 3;
        const size_t take = std::min(max_bytes, avail_bytes);
        for (size_t i = 0; i < take; ++i) {
            dst[i] = in_qwords.front().u8[bp >> 3];
            bp += 8u;
            if (bp >= 128u) {
                in_qwords.pop_front();
                bp -= 128u;
            }
        }
        return take;
    }

    template <size_t N>
    DecodeStatus peek_vlc(const VlcEntry (&tbl)[N], int16_t& out_val, uint8_t& out_bits) const noexcept {
        const size_t avail = bits_available();
        if (avail == 0) return DecodeStatus::NeedMoreData;
        const uint32_t peek = peek_bits(16);
        uint8_t max_bits = 0;
        for (size_t i = 0; i < N; ++i) {
            const uint8_t b = tbl[i].bits;
            if (b > max_bits) max_bits = b;
            if (avail >= b && (peek >> (16u - b)) == tbl[i].code) {
                out_val = tbl[i].val;
                out_bits = b;
                return DecodeStatus::Ok;
            }
        }
        if (avail < max_bits) return DecodeStatus::NeedMoreData;
        return DecodeStatus::Error;
    }

    template <size_t N>
    DecodeStatus decode_vlc(const VlcEntry (&tbl)[N], int16_t& out_val, uint8_t* out_bits = nullptr) noexcept {
        uint8_t b = 0;
        const DecodeStatus st = peek_vlc(tbl, out_val, b);
        if (st == DecodeStatus::Ok) {
            drop_bits(b);
            if (out_bits) *out_bits = b;
        }
        return st;
    }

    // Incremental, atomic-symbol 8x8 block decoder (never rolls back across 10-qword FIFO refills!)
    DecodeStatus decode_block_incremental(int comp, bool intra, bool alt_scan, bool intra_vlc,
                                          int32_t qscale, int16_t out64[64]) {
        const uint8_t* scan = kScanOrder[alt_scan ? 1 : 0];
        const uint8_t* iq = intra ? iq_intra.data() : iq_non_intra.data();
        const int32_t idp = static_cast<int32_t>((ctrl >> 16) & 3u);
        const int32_t dc_mult = 1 << (3 - std::min<int32_t>(3, idp));

        if (intra && !active_blk_dc_done) {
            int16_t dc_size = 0;
            uint8_t vlc_bits = 0;
            const DecodeStatus st = (comp < 4) ? peek_vlc(kDcLumTable, dc_size, vlc_bits)
                                               : peek_vlc(kDcChrTable, dc_size, vlc_bits);
            if (st == DecodeStatus::NeedMoreData) return DecodeStatus::NeedMoreData;
            if (st == DecodeStatus::Error) {
                ctrl |= (1u << 14); // ECD
                idct_8x8(active_blk_coeff, out64);
                clear_active_block();
                return DecodeStatus::Error;
            }
            if (bits_available() < static_cast<size_t>(vlc_bits) + static_cast<size_t>(dc_size)) {
                return DecodeStatus::NeedMoreData;
            }
            drop_bits(vlc_bits);
            int32_t dc_diff = 0;
            if (dc_size > 0) {
                const uint32_t raw = read_bits(static_cast<uint32_t>(dc_size));
                const uint32_t half = 1u << (dc_size - 1);
                dc_diff = (raw >= half) ? static_cast<int32_t>(raw)
                                        : static_cast<int32_t>(raw) - static_cast<int32_t>((1u << dc_size) - 1u);
            }
            const int pred_idx = (comp < 4) ? 0 : (comp == 4 ? 1 : 2);
            dc_pred[pred_idx] += dc_diff;
            active_blk_coeff[0] = static_cast<int16_t>(std::clamp(dc_pred[pred_idx] * dc_mult, -2048, 2047));
            active_blk_k = 1;
            active_blk_dc_done = true;
        }

        const RunLevel* tbl = (intra && intra_vlc) ? kDctB15 : kDctB14;
        const size_t tbl_len = (intra && intra_vlc) ? (sizeof(kDctB15) / sizeof(kDctB15[0]))
                                                    : (sizeof(kDctB14) / sizeof(kDctB14[0]));

        // ISO/IEC 13818-2 §7.2.2: every coded block MUST consume its terminating EOB codeword
        // even when all 63 AC coefficients are populated (k reaches 64 before EOB).
        while (active_blk_iter < 128) {
            const size_t avail = bits_available();
            if (avail < 2) return DecodeStatus::NeedMoreData;

            // Non-intra first coefficient special case: "1s" -> run=0, level=+-1
            if (!intra && active_blk_k == 0 && peek_bits(1) == 1u) {
                drop_bits(1);
                const uint32_t sign = read_bits(1);
                const int32_t lvl = sign ? -1 : 1;
                const int32_t dq = ((2 * lvl + (lvl > 0 ? 1 : -1)) * iq[0] * qscale) / 32;
                active_blk_coeff[0] = static_cast<int16_t>(std::clamp(dq, -2048, 2047));
                active_blk_k = 1;
                active_blk_iter++;
                continue;
            }

            const uint32_t peek = peek_bits(16);
            bool matched = false;
            bool eob = false;
            for (size_t i = 0; i < tbl_len; ++i) {
                const uint8_t b = tbl[i].bits;
                if (avail >= b && (peek >> (16u - b)) == tbl[i].code) {
                    if (tbl[i].level == 0) {
                        // EOB
                        drop_bits(b);
                        matched = true;
                        eob = true;
                        break;
                    }
                    if (tbl[i].level < 0) {
                        // ESCAPE needs b + 6 + 12 bits atomically before dropping
                        if (avail < static_cast<size_t>(b + 18)) return DecodeStatus::NeedMoreData;
                        drop_bits(b);
                        const int32_t run = static_cast<int32_t>(read_bits(6));
                        const uint32_t lv = read_bits(12);
                        const int32_t level = (lv & 0x800u) ? static_cast<int32_t>(lv | 0xFFFFF000u)
                                                            : static_cast<int32_t>(lv);
                        active_blk_k += run;
                        if (active_blk_k < 64) {
                            const uint8_t pos = scan[active_blk_k];
                            const int32_t dq = intra
                                ? ((2 * level * iq[pos] * qscale) / 32)
                                : (((2 * level + (level > 0 ? 1 : (level < 0 ? -1 : 0))) * iq[pos] * qscale) / 32);
                            active_blk_coeff[pos] = static_cast<int16_t>(std::clamp(dq, -2048, 2047));
                        }
                        active_blk_k++;
                        matched = true;
                        break;
                    }
                    // Normal VLC needs b + 1 (sign bit) atomically before dropping
                    if (avail < static_cast<size_t>(b + 1)) return DecodeStatus::NeedMoreData;
                    drop_bits(b);
                    int32_t level = tbl[i].level;
                    if (read_bits(1)) level = -level;
                    active_blk_k += tbl[i].run;
                    if (active_blk_k < 64) {
                        const uint8_t pos = scan[active_blk_k];
                        const int32_t dq = intra
                            ? ((2 * level * iq[pos] * qscale) / 32)
                            : (((2 * level + (level > 0 ? 1 : (level < 0 ? -1 : 0))) * iq[pos] * qscale) / 32);
                        active_blk_coeff[pos] = static_cast<int16_t>(std::clamp(dq, -2048, 2047));
                    }
                    active_blk_k++;
                    matched = true;
                    break;
                }
            }
            if (eob) break;
            if (!matched) {
                if (avail < 16) return DecodeStatus::NeedMoreData;
                ctrl |= (1u << 14); // ECD
                break;
            }
            active_blk_iter++;
        }

        // ISO/IEC 13818-2 §7.4.4 mismatch control (oddification)
        int32_t sum = 0;
        for (int i = 0; i < 64; ++i) sum += active_blk_coeff[i];
        if ((sum & 1) == 0) {
            active_blk_coeff[63] = static_cast<int16_t>(active_blk_coeff[63] ^ 1);
        }

        idct_8x8(active_blk_coeff, out64);
        if (intra) {
            for (int i = 0; i < 64; ++i) {
                out64[i] = static_cast<int16_t>(std::clamp<int32_t>(out64[i], 0, 255));
            }
        }
        clear_active_block();
        return DecodeStatus::Ok;
    }

    void finish_command() noexcept {
        busy = false;
        active_opcode = 0xFF;
        clear_active_cmd();
        update_scd_flag();
    }

    void try_continue_command(Machine* m) {
        if (!busy) return;

        switch (active_opcode) {
            case 0x1: { // IDEC: Intra macroblock decode -> RGBA32/RGB16 (incremental across 10-qword FIFO!)
                const uint32_t fb  = active_cmd_word & 0x3Fu;
                const uint32_t qsc = (active_cmd_word >> 16) & 0x1Fu;
                const bool dte = ((active_cmd_word >> 26) & 1u) != 0;
                const bool ofm = ((active_cmd_word >> 27) & 1u) != 0;

                if (!active_fb_done) {
                    if (bits_available() < fb) return;
                    drop_bits(fb);
                    active_fb_done = true;
                }

                if (!active_mb_init) {
                    const int32_t idp = static_cast<int32_t>((ctrl >> 16) & 3u);
                    const int32_t dc_reset = 128 << idp;
                    dc_pred[0] = dc_pred[1] = dc_pred[2] = dc_reset;
                    active_mb_cbp = 0x3Fu;
                    active_mb_blk = 0;
                    std::memset(active_mb_blocks, 0, sizeof(active_mb_blocks));
                    clear_active_block();
                    active_mb_init = true;
                }

                const bool alt_scan = ((ctrl >> 20) & 1u) != 0;
                const bool ivf = ((ctrl >> 21) & 1u) != 0;
                const bool qst = ((ctrl >> 22) & 1u) != 0;
                const int32_t qscale = qst ? kNonLinearQScale[qsc] : static_cast<int32_t>(qsc * 2);

                while (active_mb_blk < 6) {
                    const DecodeStatus st = decode_block_incremental(
                        active_mb_blk, true, alt_scan, ivf, qscale, active_mb_blocks[active_mb_blk]);
                    if (st == DecodeStatus::NeedMoreData) return;
                    active_mb_blk++;
                }

                uint8_t y_plane[256], cb_plane[64], cr_plane[64];
                for (int by = 0; by < 2; ++by) {
                    for (int bx = 0; bx < 2; ++bx) {
                        const int bidx = by * 2 + bx;
                        for (int r = 0; r < 8; ++r) {
                            for (int c = 0; c < 8; ++c) {
                                y_plane[(by * 8 + r) * 16 + (bx * 8 + c)] = clamp_u8(active_mb_blocks[bidx][r * 8 + c]);
                            }
                        }
                    }
                }
                for (int i = 0; i < 64; ++i) {
                    cb_plane[i] = clamp_u8(active_mb_blocks[4][i]);
                    cr_plane[i] = clamp_u8(active_mb_blocks[5][i]);
                }
                std::vector<QWord> qws;
                csc_macroblock(y_plane, cb_plane, cr_plane, ofm, dte, th0, th1, qws);
                for (const auto& q : qws) out_fifo.push_back(q);
                finish_command();
                if (m && m->dmac && !out_fifo.empty()) m->dmac->kick_from_ipu();
                break;
            }

            case 0x2: { // BDEC: exact PS2 EE Manual §7.2.6 bits: [27]=MBI, [26]=DCR, [25]=DT, [20:16]=QSC, [5:0]=FB
                const uint32_t fb  = active_cmd_word & 0x3Fu;
                const uint32_t qsc = (active_cmd_word >> 16) & 0x1Fu;
                const bool dt  = ((active_cmd_word >> 25) & 1u) != 0;
                const bool dcr = ((active_cmd_word >> 26) & 1u) != 0;
                const bool mbi = ((active_cmd_word >> 27) & 1u) != 0;

                if (!active_fb_done) {
                    if (bits_available() < fb) return;
                    drop_bits(fb);
                    active_fb_done = true;
                }

                if (!active_mb_init) {
                    uint8_t cbp = 0x3Fu;
                    if (!mbi) {
                        int16_t cbp_val = 0;
                        const DecodeStatus st = decode_vlc(kCbpTable, cbp_val);
                        if (st == DecodeStatus::NeedMoreData) return;
                        if (st == DecodeStatus::Error) {
                            ctrl |= (1u << 14);
                            cbp = 0;
                        } else {
                            cbp = static_cast<uint8_t>(cbp_val & 0x3Fu);
                        }
                    }
                    if (dcr) {
                        const int32_t idp = static_cast<int32_t>((ctrl >> 16) & 3u);
                        const int32_t reset_val = 128 << idp;
                        dc_pred[0] = dc_pred[1] = dc_pred[2] = reset_val;
                    }
                    active_mb_cbp = cbp;
                    active_mb_blk = 0;
                    std::memset(active_mb_blocks, 0, sizeof(active_mb_blocks));
                    clear_active_block();
                    active_mb_init = true;
                }

                const bool alt_scan = ((ctrl >> 20) & 1u) != 0;
                const bool ivf = ((ctrl >> 21) & 1u) != 0;
                const bool qst = ((ctrl >> 22) & 1u) != 0;
                const int32_t qscale = qst ? kNonLinearQScale[qsc] : static_cast<int32_t>(qsc * 2);

                while (active_mb_blk < 6) {
                    if (mbi || (active_mb_cbp & (1u << (5 - active_mb_blk)))) {
                        const DecodeStatus st = decode_block_incremental(
                            active_mb_blk, mbi, alt_scan, ivf, qscale, active_mb_blocks[active_mb_blk]);
                        if (st == DecodeStatus::NeedMoreData) return;
                    }
                    active_mb_blk++;
                }

                ctrl = (ctrl & ~(0x3Fu << 8)) | (static_cast<uint32_t>(active_mb_cbp) << 8);

                // PS2 EE Manual §7.2.6 Fig 7-11: BDEC outputs 48 qwords (768B = 384 int16_t):
                //   - 256 int16_t: 16x16 raster Y plane (DT=0 frame DCT, DT=1 field DCT)
                //   -  64 int16_t: 8x8 Cb plane
                //   -  64 int16_t: 8x8 Cr plane
                int16_t mb_out[384] = {};
                if (!dt) {
                    for (int r = 0; r < 8; ++r) {
                        std::memcpy(&mb_out[r * 16 + 0],       &active_mb_blocks[0][r * 8], 8 * sizeof(int16_t));
                        std::memcpy(&mb_out[r * 16 + 8],       &active_mb_blocks[1][r * 8], 8 * sizeof(int16_t));
                        std::memcpy(&mb_out[(r + 8) * 16 + 0], &active_mb_blocks[2][r * 8], 8 * sizeof(int16_t));
                        std::memcpy(&mb_out[(r + 8) * 16 + 8], &active_mb_blocks[3][r * 8], 8 * sizeof(int16_t));
                    }
                } else {
                    for (int r = 0; r < 8; ++r) {
                        std::memcpy(&mb_out[(r * 2) * 16 + 0],     &active_mb_blocks[0][r * 8], 8 * sizeof(int16_t));
                        std::memcpy(&mb_out[(r * 2) * 16 + 8],     &active_mb_blocks[1][r * 8], 8 * sizeof(int16_t));
                        std::memcpy(&mb_out[(r * 2 + 1) * 16 + 0], &active_mb_blocks[2][r * 8], 8 * sizeof(int16_t));
                        std::memcpy(&mb_out[(r * 2 + 1) * 16 + 8], &active_mb_blocks[3][r * 8], 8 * sizeof(int16_t));
                    }
                }
                std::memcpy(&mb_out[256], active_mb_blocks[4], 64 * sizeof(int16_t));
                std::memcpy(&mb_out[320], active_mb_blocks[5], 64 * sizeof(int16_t));

                for (int q = 0; q < 48; ++q) {
                    QWord qw{};
                    std::memcpy(qw.u8, reinterpret_cast<const uint8_t*>(mb_out) + q * 16, 16);
                    out_fifo.push_back(qw);
                }
                finish_command();
                if (m && m->dmac && !out_fifo.empty()) m->dmac->kick_from_ipu();
                break;
            }

            case 0x3: { // VDEC: streaming MPEG-2 VLC lookup; PS2 returns (code_len << 16) | (uint16_t)val (0 on error)
                const uint32_t fb  = active_cmd_word & 0x3Fu;
                const uint32_t tbl = (active_cmd_word >> 26) & 0x3u;
                if (!active_fb_done) {
                    if (bits_available() < fb) return;
                    drop_bits(fb);
                    active_fb_done = true;
                }
                int16_t res = 0;
                uint8_t code_bits = 0;
                DecodeStatus st = DecodeStatus::Error;
                switch (tbl) {
                    case 0: st = decode_vlc(kMbaiTable, res, &code_bits); break;
                    case 1: {
                        const uint32_t pct = (ctrl >> 24) & 7u;
                        if (pct == 1u) st = decode_vlc(kMbtITable, res, &code_bits);
                        else if (pct == 2u) st = decode_vlc(kMbtPTable, res, &code_bits);
                        else st = decode_vlc(kMbtBTable, res, &code_bits);
                        break;
                    }
                    case 2: st = decode_vlc(kMotionCodeTable, res, &code_bits); break;
                    case 3: st = decode_vlc(kDmvTable, res, &code_bits); break;
                }
                if (st == DecodeStatus::NeedMoreData) return; // Keep BUSY until TO_IPU refills!
                if (st == DecodeStatus::Error) {
                    ctrl |= (1u << 14); // ECD
                    cmd_result = 0;
                } else {
                    cmd_result = (static_cast<uint32_t>(code_bits) << 16) | static_cast<uint16_t>(res);
                }
                finish_command();
                break;
            }

            case 0x4: { // FDEC: Advance FB bits immediately when available, then wait for >= 32 bits to return next 32 bits
                const uint32_t fb = active_cmd_word & 0x3Fu;
                if (!active_fb_done) {
                    if (bits_available() < fb) return;
                    drop_bits(fb);
                    active_fb_done = true;
                }
                if (bits_available() < 32u) return;
                cmd_result = peek_bits(32);
                finish_command();
                break;
            }

            case 0x5: { // SETIQ: skip FB bits, then stream 64 unaligned zig-zag bytes (512 bits) into raster IQ table
                const uint32_t fb = active_cmd_word & 0x3Fu;
                if (!active_fb_done) {
                    if (bits_available() < fb) return;
                    drop_bits(fb);
                    active_fb_done = true;
                }
                const bool non_intra = ((active_cmd_word >> 27) & 1u) != 0;
                uint8_t* dst = non_intra ? iq_non_intra.data() : iq_intra.data();
                while (active_raw_pos < 64u && bits_available() >= 8u) {
                    dst[kScanOrder[0][active_raw_pos++]] = static_cast<uint8_t>(read_bits(8));
                }
                if (active_raw_pos == 64u) finish_command();
                break;
            }

            case 0x6: { // SETVQ: stream 32 bytes (2 qwords)
                if (active_raw_pos < 32u) {
                    active_raw_pos += pop_raw_bytes_partial(active_raw_buf + active_raw_pos, 32u - active_raw_pos);
                }
                if (active_raw_pos == 32u) {
                    std::memcpy(vq_clut.data(), active_raw_buf, 32);
                    finish_command();
                }
                break;
            }

            case 0x7: { // CSC: incremental 384-byte (24-qword) accumulation per MB (zero deadlock on 10-qword FIFO!)
                const bool rgb16  = ((active_cmd_word >> 27) & 1u) != 0;
                const bool dither = ((active_cmd_word >> 26) & 1u) != 0;
                while (active_mb_rem > 0) {
                    if (active_raw_pos < 384u) {
                        const size_t got = pop_raw_bytes_partial(active_raw_buf + active_raw_pos, 384u - active_raw_pos);
                        active_raw_pos += got;
                        if (active_raw_pos < 384u) break;
                    }
                    std::vector<QWord> qws;
                    qws.reserve(rgb16 ? 32 : 64);
                    csc_macroblock(active_raw_buf, active_raw_buf + 256, active_raw_buf + 320,
                                   rgb16, dither, th0, th1, qws);
                    for (const auto& q : qws) out_fifo.push_back(q);
                    active_raw_pos = 0;
                    active_mb_rem--;
                }
                if (active_mb_rem == 0) finish_command();
                if (m && m->dmac && !out_fifo.empty()) m->dmac->kick_from_ipu();
                break;
            }

            case 0x8: { // PACK: incremental 1024-byte (64-qword) accumulation per MB (zero deadlock on 10-qword FIFO!)
                const bool indx4 = ((active_cmd_word >> 27) & 1u) != 0;
                while (active_mb_rem > 0) {
                    if (active_raw_pos < 1024u) {
                        const size_t got = pop_raw_bytes_partial(active_raw_buf + active_raw_pos, 1024u - active_raw_pos);
                        active_raw_pos += got;
                        if (active_raw_pos < 1024u) break;
                    }
                    const uint8_t* rgba = active_raw_buf;
                    if (!indx4) {
                        uint16_t pix16[256];
                        for (size_t i = 0; i < 256; ++i) {
                            const uint16_t r5 = rgba[i * 4 + 0] >> 3;
                            const uint16_t g5 = rgba[i * 4 + 1] >> 3;
                            const uint16_t b5 = rgba[i * 4 + 2] >> 3;
                            const uint16_t a1 = (rgba[i * 4 + 3] >= 0x40u) ? 1u : 0u;
                            pix16[i] = static_cast<uint16_t>(r5 | (g5 << 5) | (b5 << 10) | (a1 << 15));
                        }
                        for (size_t q = 0; q < 32; ++q) {
                            QWord qw{};
                            std::memcpy(qw.u8, reinterpret_cast<const uint8_t*>(pix16) + q * 16, 16);
                            out_fifo.push_back(qw);
                        }
                    } else {
                        uint8_t idx4[128] = {};
                        for (size_t i = 0; i < 256; ++i) {
                            const int r5 = rgba[i * 4 + 0] >> 3;
                            const int g5 = rgba[i * 4 + 1] >> 3;
                            const int b5 = rgba[i * 4 + 2] >> 3;
                            int best = 0;
                            int best_dist = 0x7FFFFFFF;
                            for (int c = 0; c < 16; ++c) {
                                const int cr = (vq_clut[c]) & 31;
                                const int cg = (vq_clut[c] >> 5) & 31;
                                const int cb = (vq_clut[c] >> 10) & 31;
                                const int d = (r5 - cr) * (r5 - cr) + (g5 - cg) * (g5 - cg) + (b5 - cb) * (b5 - cb);
                                if (d < best_dist) { best_dist = d; best = c; }
                            }
                            if ((i & 1u) == 0u) idx4[i >> 1] = static_cast<uint8_t>(best);
                            else idx4[i >> 1] |= static_cast<uint8_t>(best << 4);
                        }
                        for (size_t q = 0; q < 8; ++q) {
                            QWord qw{};
                            std::memcpy(qw.u8, idx4 + q * 16, 16);
                            out_fifo.push_back(qw);
                        }
                    }
                    active_raw_pos = 0;
                    active_mb_rem--;
                }
                if (active_mb_rem == 0) finish_command();
                if (m && m->dmac && !out_fifo.empty()) m->dmac->kick_from_ipu();
                break;
            }

            default:
                finish_command();
                break;
        }
    }
};

Ipu::Ipu(Machine* m) : machine_(m), impl_(std::make_unique<Impl>()) {
    reset();
}

Ipu::~Ipu() = default;

void Ipu::reset() {
    impl_->reset();
}

uint64_t Ipu::read_reg(uint32_t addr) {
    const uint32_t off = addr & 0x3Fu;
    switch (off) {
        case 0x00: { // IPU_CMD
            uint64_t res = impl_->cmd_result & 0xFFFFFFFFULL;
            if (impl_->busy) res |= (1ULL << 63);
            return res;
        }
        case 0x10: { // IPU_CTRL
            impl_->update_scd_flag();
            uint32_t c = impl_->ctrl & ~0x800000FFu;
            c |= impl_->ifc_count() & 0xFu;
            c |= static_cast<uint32_t>((std::min<size_t>(8u, impl_->out_fifo.size()) & 0xFu) << 4);
            if (impl_->busy) c |= (1u << 31);
            return c;
        }
        case 0x20: { // IPU_BP: exact invariant ((IFC + FP) * 128) - BP == bits_available()
            const uint32_t bp_val = impl_->in_qwords.empty()
                ? (impl_->pending_bclr_bp & 0x7Fu)
                : (impl_->bp & 0x7Fu);
            const uint32_t ifc = impl_->ifc_count() & 0xFu;
            const uint32_t fp  = impl_->fp_count() & 0x3u;
            return static_cast<uint64_t>(bp_val | (ifc << 8) | (fp << 16));
        }
        case 0x30: { // IPU_TOP: bit 63 BUSY when command busy OR < 32 bits valid in FIFO
            uint64_t top = impl_->peek_bits(32);
            if (impl_->busy || impl_->bits_available() < 32u) top |= (1ULL << 63);
            return top;
        }
        default:
            return 0;
    }
}

void Ipu::write_reg(uint32_t addr, uint64_t val) {
    const uint32_t off = addr & 0x3Fu;
    const uint32_t w = static_cast<uint32_t>(val);

    if (off == 0x10) { // IPU_CTRL
        if (w & (1u << 30)) { // RST
            impl_->reset();
            if (machine_ && machine_->dmac && in_fifo_free_qwc() > 0) {
                machine_->dmac->kick_to_ipu();
            }
            return;
        }
        constexpr uint32_t kWritableMask = (3u << 16) | (1u << 20) | (1u << 21) | (1u << 22) | (1u << 23) | (7u << 24);
        impl_->ctrl = (impl_->ctrl & ~kWritableMask) | (w & kWritableMask);
        return;
    }

    if (off != 0x00) return;

    const uint8_t opcode = static_cast<uint8_t>((w >> 28) & 0xFu);
    impl_->ctrl &= ~(1u << 14); // Clear ECD on new command

    switch (opcode) {
        case 0x0: { // BCLR: clear input FIFO and record full 0..127 bit skip for next TO_IPU qword!
            impl_->in_qwords.clear();
            impl_->bp = 0;
            impl_->pending_bclr_bp = w & 0x7Fu;
            impl_->busy = false;
            impl_->active_opcode = 0xFF;
            impl_->clear_active_cmd();
            impl_->cmd_result = 0;
            impl_->update_scd_flag();
            break;
        }

        case 0x1: // IDEC
        case 0x2: // BDEC
        case 0x3: // VDEC
        case 0x4: // FDEC
        case 0x5: // SETIQ
        case 0x6: // SETVQ
        case 0x7: // CSC
        case 0x8: // PACK
        {
            impl_->active_opcode = opcode;
            impl_->active_cmd_word = w;
            impl_->clear_active_cmd();
            impl_->active_mb_rem = (opcode == 0x7 || opcode == 0x8) ? (w & 0x7FFu) : 1u;
            impl_->busy = true;
            impl_->try_continue_command(machine_);
            break;
        }

        case 0x9: { // SETTH
            impl_->th0 = static_cast<uint16_t>(w & 0x1FFu);
            impl_->th1 = static_cast<uint16_t>((w >> 16) & 0x1FFu);
            impl_->busy = false;
            break;
        }

        default:
            impl_->busy = false;
            break;
    }

    // Refill throttled TO_IPU DMA (CH4) whenever input FIFO space opened up!
    if (machine_ && machine_->dmac && in_fifo_free_qwc() > 0) {
        machine_->dmac->kick_to_ipu();
    }
}

void Ipu::write_in_fifo(const uint8_t* qwords, size_t qwc) {
    if (!qwords || qwc == 0) return;
    // PS2 EE Manual §7.2.4: straight big-endian stream byte order p[0]..p[15] (NO 32-bit byte swap!)
    for (size_t q = 0; q < qwc; ++q) {
        QWord qw{};
        std::memcpy(qw.u8, qwords + q * 16, 16);
        impl_->in_qwords.push_back(qw);
    }
    if (impl_->pending_bclr_bp > 0 && !impl_->in_qwords.empty()) {
        const uint32_t skip = impl_->pending_bclr_bp;
        impl_->pending_bclr_bp = 0;
        impl_->drop_bits(skip);
    }
    impl_->update_scd_flag();
    impl_->try_continue_command(machine_);
}

size_t Ipu::read_out_fifo(uint8_t* qwords, size_t max_qwc) {
    if (!qwords || max_qwc == 0) return 0;
    const size_t n = std::min(max_qwc, impl_->out_fifo.size());
    for (size_t i = 0; i < n; ++i) {
        std::memcpy(qwords + i * 16, impl_->out_fifo.front().u8, 16);
        impl_->out_fifo.pop_front();
    }
    return n;
}

size_t Ipu::out_fifo_qwc() const {
    return impl_->out_fifo.size();
}

size_t Ipu::in_fifo_free_qwc() const {
    // Exact PS2 IPU hardware capacity: FP (2 internal qwords) + IFC (8 FIFO qwords) = 10 qwords.
    // Guarantees (FP + IFC) == in_qwords.size() for sceIpuStopDMA / sceIpuRestartDMA rewind math!
    return (impl_->in_qwords.size() < 10u) ? (10u - impl_->in_qwords.size()) : 0u;
}

bool Ipu::has_irq() const {
    return impl_->irq_pending;
}

void Ipu::save_state(StateWriter& w) const {
    constexpr uint32_t kIpuStateVer = 1u;
    w.write_u32(kIpuStateVer);

    // Input & output quadword FIFOs + bit pointers
    w.write_u32(static_cast<uint32_t>(impl_->in_qwords.size()));
    for (const auto& qw : impl_->in_qwords) w.write_bytes(qw.u8, 16u);
    w.write_u32(impl_->bp);
    w.write_u32(impl_->pending_bclr_bp);

    w.write_u32(static_cast<uint32_t>(impl_->out_fifo.size()));
    for (const auto& qw : impl_->out_fifo) w.write_bytes(qw.u8, 16u);

    // Registers & status flags
    w.write_u64(impl_->cmd_result);
    w.write_u32(impl_->ctrl);
    w.write_u16(impl_->th0);
    w.write_u16(impl_->th1);
    w.write_bool(impl_->busy);
    w.write_bool(impl_->irq_pending);

    // Active streaming command state (mid-BDEC / mid-CSC resumption)
    w.write_u32(impl_->active_cmd_word);
    w.write_u32(impl_->active_mb_rem);
    w.write_u8(impl_->active_opcode);
    w.write_bool(impl_->active_fb_done);
    w.write_bool(impl_->active_mb_init);
    w.write_u8(impl_->active_mb_cbp);
    w.write_i32(impl_->active_mb_blk);
    w.write_bool(impl_->active_blk_dc_done);
    w.write_i32(impl_->active_blk_k);
    w.write_i32(impl_->active_blk_iter);
    w.write_bytes(impl_->active_blk_coeff, sizeof(impl_->active_blk_coeff));
    w.write_bytes(impl_->active_mb_blocks, sizeof(impl_->active_mb_blocks));
    w.write_bytes(impl_->active_raw_buf, sizeof(impl_->active_raw_buf));
    w.write_u32(static_cast<uint32_t>(impl_->active_raw_pos));
    w.write_bool(impl_->active_raw_aligned);

    // Quantization, VQ tables & DC predictors
    w.write_bytes(impl_->iq_intra.data(), impl_->iq_intra.size());
    w.write_bytes(impl_->iq_non_intra.data(), impl_->iq_non_intra.size());
    w.write_bytes(impl_->vq_clut.data(), impl_->vq_clut.size() * sizeof(uint16_t));
    w.write_i32(impl_->dc_pred[0]);
    w.write_i32(impl_->dc_pred[1]);
    w.write_i32(impl_->dc_pred[2]);
}

bool Ipu::load_state(StateReader& r) {
    constexpr uint32_t kIpuStateVer   = 1u;
    constexpr uint32_t kMaxInQwords   = 1024u;
    constexpr uint32_t kMaxOutQwords  = 65536u;

    const uint32_t ver = r.read_u32();
    if (!r.ok() || ver != kIpuStateVer) return false;

    auto next = std::make_unique<Impl>();

    const uint32_t in_n = r.read_u32();
    if (!r.ok() || in_n > kMaxInQwords) return false;
    for (uint32_t i = 0; i < in_n; ++i) {
        QWord qw{};
        if (!r.read_bytes(qw.u8, 16u)) return false;
        next->in_qwords.push_back(qw);
    }
    next->bp              = r.read_u32();
    next->pending_bclr_bp = r.read_u32();
    if (!r.ok() || next->bp >= 128u || next->pending_bclr_bp >= 128u) return false;

    const uint32_t out_n = r.read_u32();
    if (!r.ok() || out_n > kMaxOutQwords) return false;
    for (uint32_t i = 0; i < out_n; ++i) {
        QWord qw{};
        if (!r.read_bytes(qw.u8, 16u)) return false;
        next->out_fifo.push_back(qw);
    }

    next->cmd_result  = r.read_u64();
    next->ctrl        = r.read_u32();
    next->th0         = r.read_u16();
    next->th1         = r.read_u16();
    next->busy        = r.read_bool();
    next->irq_pending = r.read_bool();

    next->active_cmd_word    = r.read_u32();
    next->active_mb_rem      = r.read_u32();
    next->active_opcode      = r.read_u8();
    next->active_fb_done     = r.read_bool();
    next->active_mb_init     = r.read_bool();
    next->active_mb_cbp      = r.read_u8();
    next->active_mb_blk      = r.read_i32();
    next->active_blk_dc_done = r.read_bool();
    next->active_blk_k       = r.read_i32();
    next->active_blk_iter    = r.read_i32();
    if (!r.read_bytes(next->active_blk_coeff, sizeof(next->active_blk_coeff)) ||
        !r.read_bytes(next->active_mb_blocks, sizeof(next->active_mb_blocks)) ||
        !r.read_bytes(next->active_raw_buf, sizeof(next->active_raw_buf))) {
        return false;
    }
    const uint32_t raw_pos = r.read_u32();
    next->active_raw_aligned = r.read_bool();
    if (!r.ok() ||
        next->active_mb_blk < 0 || next->active_mb_blk > 6 ||
        next->active_blk_k < 0 || next->active_blk_k > 64 ||
        next->active_blk_iter < 0 || next->active_blk_iter > 256 ||
        raw_pos > sizeof(next->active_raw_buf)) {
        return false;
    }
    next->active_raw_pos = raw_pos;

    if (!r.read_bytes(next->iq_intra.data(), next->iq_intra.size()) ||
        !r.read_bytes(next->iq_non_intra.data(), next->iq_non_intra.size()) ||
        !r.read_bytes(next->vq_clut.data(), next->vq_clut.size() * sizeof(uint16_t))) {
        return false;
    }
    next->dc_pred[0] = r.read_i32();
    next->dc_pred[1] = r.read_i32();
    next->dc_pred[2] = r.read_i32();
    if (!r.ok()) return false;

    impl_ = std::move(next);
    return true;
}

} // namespace cod3
