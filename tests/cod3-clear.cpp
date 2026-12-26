// Exercise the actual eligibility function from the packaged patch.
// These are synthetic draw records. No disc, runtime or Metal device is needed.
#include <cassert>
#include <cstdint>
#include <cstring>
#include <vector>

using Word = std::uint32_t;
constexpr Word PSMCT32 = 0, PSMCT16S = 10, PSMZ32 = 48, PSMZ24 = 49;
constexpr Word kPrimWords = 28, kSetupWords = 40;

struct Batch {
    int minx = 0, miny = 0, maxx = 511, maxy = 223;
    Word fbp = 7168, fbw = 8, fpsm = PSMCT32, zbp = 8960, zpsm = PSMZ32;
    bool zwrite = true;
    std::vector<Word> setups, prims;
};

static float u2f(Word bits) {
    float value;
    std::memcpy(&value, &bits, sizeof(value));
    return value;
}

static Word f2u(float value) {
    Word bits;
    std::memcpy(&bits, &value, sizeof(bits));
    return bits;
}

#include "page_clear.inc"

static Batch strips(unsigned count) {
    Batch b;
    b.setups = {0x2a00, b.fbp, b.fbw, b.fpsm, 0, b.zbp, b.zpsm,
                count == 32 ? 0x68100u : 0x44100u, 0, 128, 511u << 16, 223u << 16};
    b.setups.resize(kSetupWords);
    b.prims.resize(count * kPrimWords);
    for (unsigned i = 0; i < count; ++i) {
        const Word x = (i % 16) * 32;
        Word *p = b.prims.data() + i * kPrimWords;
        p[1] = 1;
        p[2] = x;
        p[3] = (223u << 16) | (x + 31);
        p[4] = f2u(x);
        p[6] = f2u(32);
        p[7] = f2u(224);
        p[13] = 0x89abcdef;
        p[24] = 0xf00dbead;
    }
    return b;
}

int main() {
    for (unsigned count : {16u, 32u}) {
        Batch b = strips(count);
        assert(page_clear(b, count));
        assert(!page_clear(b, count - 1));
        // A single mismatched record in either pass must restore general rasterization.
        for (unsigned i = 0; i < count; ++i) {
            for (unsigned field : {0, 1, 2, 3, 4, 5, 6, 7, 13, 24}) {
                Word &v = b.prims[i * kPrimWords + field];
                v ^= 1u;
                assert(!page_clear(b, count));
                v ^= 1u;
            }
        }
        b.setups[11] = 222u << 16;
        assert(!page_clear(b, count));
        b = strips(count);
        b.setups[4] = 1;
        assert(!page_clear(b, count));
        b = strips(count);
        b.zwrite = false;
        assert(!page_clear(b, count));
    }
    Batch b = strips(32);
    b.setups[7] = 0x44100;
    assert(!page_clear(b, 32));
    b = strips(32);
    b.zbp = b.fbp;
    b.setups[5] = b.zbp;
    assert(!page_clear(b, 32));
}
