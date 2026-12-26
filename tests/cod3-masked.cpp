// Differential test of ARM64 masked VIF1 against per-lane GS-independent writes.
#include <arm_neon.h>
#include <array>
#include <cassert>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <sys/mman.h>
#include <unistd.h>
#include "special.inc"

using Cell = std::array<std::uint32_t, 4>;
using Bank = std::array<Cell, 1024>;

static std::uint32_t random_word() {
    static std::uint32_t v = 0x07601e8du;
    v ^= v << 13;
    v ^= v >> 17;
    return v ^= v << 5;
}

int main() {
    const auto page = static_cast<std::size_t>(sysconf(_SC_PAGESIZE));
    auto buf = static_cast<std::uint8_t *>(mmap(nullptr, page * 2, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0));
    assert(buf != MAP_FAILED && mprotect(buf + page, page, PROT_NONE) == 0);
    unsigned total = 0;
    unsigned long long written = 0;
    Bank bank{};
    for (auto &q : bank) for (auto &v : q) v = random_word();
    Cell row{};
    for (std::uint32_t op = 96; op <= 127; ++op)
        for (unsigned mode = 0; mode < 4; ++mode)
            for (unsigned usn = 0; usn < 2; ++usn)
                for (unsigned mask = 0; mask < 256; ++mask) {
                    bool expected = (op == 127 && mode == 0 && mask == 0x40) ||
                                    ((op == 117 || op == 118) && !usn && mode == 2 && (mask == 0xd0 || mask == 0xf0));
                    expected |= mode == 0 && (
                        (op == 0x70 && (mask == 0xfc || mask == 0x3f)) ||
                        (op == 0x71 && usn && (mask == 0xcf || mask == 0x3f)) ||
                        (op == 0x75 && !usn && mask == 0xf0) ||
                        (op == 0x74 && (mask == 0x50 || mask == 0xd0 || mask == 0xf0)) ||
                        (op == 0x7a && usn && (mask == 0x40 || mask == 0xc0)));
                    expected |= mode == 2 && !usn && (
                        (op == 0x74 && mask == 0xf0) ||
                        (op >= 0x78 && op <= 0x7a && mask == 0xc0));
                    const unsigned probe = (op << 24) | (usn << 14);
                    const bool actual = unpack_masked_vu1(probe, mode, mask, 0, 1, 1, buf,
                        reinterpret_cast<std::uint8_t *>(&bank), row.data());
                    assert(expected == actual);
                    if (!actual) continue;
                    for (unsigned i = 0; i < 2048; ++i) {
                        const unsigned count = 1 + i % 256;
                        const unsigned step = 1 + random_word() % 255;
                        const unsigned start = random_word() % 2047;
                        const unsigned width = 4u >> (op & 3u);
                        const unsigned components = ((op >> 2) & 3u) + 1;
                        const unsigned stride = op == 127 ? 2 : width * components;
                        std::uint8_t *src = buf + page - count * stride;
                        for (unsigned j = 0; j < count * stride; ++j) src[j] = random_word() >> 24;
                        for (auto &v : row) v = random_word();
                        Cell refrow = row;
                        Bank ref = bank;
                        const auto cmd = probe | (random_word() & 0x80ffbfffu);
                        const auto masks = mask | (random_word() << 8);
                        assert(unpack_masked_vu1(cmd, mode, masks, start, step, count, src,
                            reinterpret_cast<std::uint8_t *>(&bank), row.data()));
                        for (unsigned j = 0; j < count; ++j) {
                            auto &dst = ref[(start + j * step) % 1024];
                            const auto *p = src + j * stride;
                            for (unsigned lane = 0; lane < 4; ++lane) {
                                const auto action = (mask >> (lane * 2)) & 3u;
                                if (action == 3) continue;
                                if (action == 1) {
                                    dst[lane] = refrow[lane];
                                    continue;
                                }
                                assert(action == 0);
                                unsigned v = 0;
                                if (op == 127) {
                                    const unsigned packed = p[0] + p[1] * 256;
                                    v = ((packed >> (lane * 5)) & 31) * 8;
                                } else {
                                    assert(components == 1 || lane < components);
                                    const auto *q = p + (components == 1 ? 0 : lane * width);
                                    for (unsigned k = 0; k < width; ++k) v |= unsigned(q[k]) << (8 * k);
                                    const auto sign = 1u << (width * 8 - 1);
                                    if (!usn) v = (v ^ sign) - sign;
                                }
                                if (mode == 2) v = (refrow[lane] += v);
                                dst[lane] = v;
                            }
                        }
                        assert(refrow == row && ref == bank);
                        ++total;
                        written += count;
                    }
                }
    munmap(buf, page * 2);
    std::printf("PASS 65536 predicates, %u masked transfers, %llu vectors, guard page\n", total, written);
}
