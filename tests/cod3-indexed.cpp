// C++17 differential test. Extract clean_indexed_read verbatim into corner.inc.
// The stub supplies an inclusive, pre-repeat texel box from sprite_taps.
#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdio>
#include <cstdlib>

constexpr unsigned PSMT8 = 0x13, PSMT4 = 0x14, blocks = 16384;
struct Range { std::uint64_t lo = ~0ull, hi = 0; };
struct { std::uint64_t written[blocks]{}; } g_exact;
struct Box { int u0, v0, u1, v1; } taps;
static bool known = true;

static bool sprite_taps(const std::uint32_t *, const std::uint32_t *, int, int, int, int,
                        int lo[2], int hi[2]) {
    lo[0] = taps.u0; lo[1] = taps.v0;
    hi[0] = taps.u1; hi[1] = taps.v1;
    return known;
}

// A page contains 8x4 T8 cells or 4x8 T4 cells. Interleave cell indices
// in GS order. Word offsets inside a 256-byte block cannot affect this test.
static unsigned word_at(const std::uint32_t *f, unsigned u, unsigned v) {
    const bool t8 = f[2] == PSMT8;
    const unsigned x = u / (t8 ? 16 : 32), y = v / 16;
    const unsigned a = t8 ? x : y, b = t8 ? y : x;
    const unsigned cell = (a & 1) + 2*(b & 1) + 2*(a & 2) + 4*(b & 2) + 4*(a & 4);
    const unsigned page = u / 128 + v / (t8 ? 64 : 128) * f[1];
    return 64 * ((f[0] + page * 32 + cell) % blocks);
}

#include "corner.inc"

using Setup = std::array<std::uint32_t, 40>;
static unsigned checks, boxes, texels, hazards;

static Setup texture(unsigned psm, unsigned tw, unsigned th, unsigned base) {
    Setup s{};
    s[14] = s[27] = psm;
    s[15] = tw | (th << 8);
    s[25] = base;
    s[26] = std::max(1u, (1u << tw) / 128u);
    return s;
}

static void check(const Setup &s, bool expected, Range span = {}) {
    Range got;
    const std::uint32_t rec[28]{};
    const bool ok = clean_indexed_read(rec, s.data(), 0, 0, 7, 7, got);
    ++checks;
    if (ok == expected && got.lo == span.lo && got.hi == span.hi) return;
    std::fprintf(stderr, "check %u failed psm=%x size=%x mode=%x base=%u taps=(%d,%d)..(%d,%d) "
                 "expected=%d got=%d expected bytes=[%llu,%llu) got=[%llu,%llu)\n",
                 checks, s[14], s[15], s[7], s[25], taps.u0, taps.v0, taps.u1, taps.v1,
                 expected, ok, (unsigned long long)span.lo, (unsigned long long)span.hi,
                 (unsigned long long)got.lo, (unsigned long long)got.hi);
    std::exit(1);
}

// Enumerate every tap with signed Euclidean modulo. The oracle never uses
// the helper's corner selection or its power-of-two coordinate masks.
static void differential(const Setup &s, Box box) {
    taps = box;
    ++boxes;
    const int width = 1 << (s[15] & 255), height = 1 << (s[15] >> 8);
    std::array<unsigned, 256> touched;
    unsigned n = 0;
    for (int v = box.v0; v <= box.v1; ++v)
        for (int u = box.u0; u <= box.u1; ++u) {
            const unsigned x = (u % width + width) % width;
            const unsigned y = (v % height + height) % height;
            const unsigned block = word_at(s.data() + 25, x, y) / 64;
            ++texels;
            if (std::find(touched.begin(), touched.begin() + n, block) == touched.begin() + n)
                touched[n++] = block;
        }
    const auto bounds = std::minmax_element(touched.begin(), touched.begin() + n);
    const Range span{*bounds.first * 256u, (*bounds.second + 1u) * 256u};
    check(s, true, span);
    // Dirty one touched block at a time, even if only its highest word is
    // pending. A dirty block outside the footprint must not disable the test.
    for (unsigned i = 0; i < n; ++i) {
        g_exact.written[touched[i]] = 1ull << ((checks + i) % 64);
        check(s, false);
        ++hazards;
        g_exact.written[touched[i]] = 0;
    }
    const unsigned other = (touched[0] + 8192) % blocks;
    if (std::find(touched.begin(), touched.begin() + n, other) == touched.begin() + n) {
        g_exact.written[other] = ~0ull;
        check(s, true, span);
        g_exact.written[other] = 0;
    }
}

int main() {
    for (unsigned psm : {PSMT8, PSMT4}) {
        const int cell = psm == PSMT8 ? 16 : 32;
        for (unsigned tw = 0; tw <= 10; ++tw)
            for (unsigned th = 0; th <= 10; ++th) {
                const auto s = texture(psm, tw, th, blocks - 1);
                const int w = 1 << tw, h = 1 << th;
                for (int x : {-2*w-1, -7, 0, cell-1, w-1, w+5})
                    for (int y : {-3*h-1, -5, 0, 15, h-1, h+2})
                        for (int dx : {0, 1, 14, 15})
                            for (int dy : {0, 1, 14, 15})
                                differential(s, {x, y, x+dx, y+dy});
            }

        auto s = texture(psm, 10, 10, 10752);
        // Sweep each legal span across horizontal, vertical and double seams.
        for (int dx = 0; dx < 16; ++dx)
            for (int dy = 0; dy < 16; ++dy) {
                differential(s, {-1, 0, dx-1, dy});
                differential(s, {0, 1023, dx, 1023+dy});
                differential(s, {127, 127, 127+dx, 127+dy});
            }

        // Wider boxes can contain a dirty interior cell missed by all corners.
        taps = {0, 0, 2*cell, 32};
        const unsigned middle = word_at(s.data()+25, cell, 16) / 64;
        g_exact.written[middle] = 1;
        check(s, false);
        g_exact.written[middle] = 0;
        for (Box bad : {Box{1,0,0,0}, Box{0,1,0,0}, Box{0,0,16,0}, Box{0,0,0,16}}) {
            taps = bad;
            check(s, false);
        }
        taps = {0, 0, 7, 7};
        known = false;
        check(s, false);
        known = true;
        for (unsigned mode = 1; mode < 16; ++mode) {
            s[7] = mode << 24;
            check(s, false);
        }
        check(texture(psm, 11, 7, 0), false);
        check(texture(psm, 7, 11, 0), false);
    }
    for (unsigned psm : {0u, 1u, 0x1bu, 0x24u, 0x2cu, 0x30u})
        check(texture(psm, 8, 8, 0), false);
    std::printf("Indexed read mask PASS: %u boxes, %u texels, %u dirty blocks, %u checks\n",
                boxes, texels, hazards, checks);
}
