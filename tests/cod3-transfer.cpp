// Compile the installed renderer's planner against synthetic GS records.
// No game data or Metal device is required.
#include "metal_transfer.hpp"
#include <cassert>
#include <cstdio>

using namespace ps2::gs::gpu::mtl;
constexpr unsigned PSMCT16S = 10, PSMZ24 = 49, kPrimWords = 28, kSetupWords = 40, kKindMask = 255;
struct Batch {
    bool has_self_tex = false, zwrite = false;
    unsigned fbw = 8, fpsm = PSMCT16S, zpsm = PSMZ24, fbp = 10752, zbp = 7168;
    int minx = 0, miny = 0, maxx = 511, maxy = 499;
    std::vector<unsigned> prims, setups;
};
#include "shadow.inc"

static void check_shadow() {
    Batch b;
    b.prims.resize(2 * kPrimWords);
    b.setups.resize(2 * kSetupWords);
    for (unsigned i : {0u, 1u}) {
        auto s = b.setups.data() + i * kSetupWords;
        s[0] = 544; s[1] = b.fbp; s[2] = b.fbw; s[3] = b.fpsm; s[4] = 0xffffff;
        s[5] = b.zbp; s[6] = b.zpsm; s[7] = (2 - i) << 8;
        b.prims[i*kPrimWords] = i;
        b.prims[i*kPrimWords + 3] = (i ? 499u : 127u) << 16;
    }
    assert(independent_shadow_depth(b, 2));
    for (unsigned i : {0u, 1u, 2u, 3u, 4u, 5u, 6u, 7u}) {
        auto other = b;
        other.setups[kSetupWords+i] ^= (i == 0 ? 32 : i == 7 ? 256 : 1);
        assert(!independent_shadow_depth(other, 2));
    }
    b.prims[3] = 446u << 16;
    assert(independent_shadow_depth(b, 2));
    b.prims[3] = 447u << 16;
    assert(!independent_shadow_depth(b, 2));
    b.prims[3] = 127u << 16;
    b.zwrite = true;
    assert(!independent_shadow_depth(b, 2));
    b.zwrite = false;
    b.has_self_tex = true;
    assert(!independent_shadow_depth(b, 2));
    b.has_self_tex = false;
    b.prims[1] = 1;
    assert(!independent_shadow_depth(b, 2));
    b.prims[1] = 0;
    b.prims[0] = 2;
    assert(!independent_shadow_depth(b, 2));
}

static void check_slots() {
    std::vector<CmdDesc> c(5);
    unsigned params[64]{}, data[56]{};
    params[1] = 0;
    data[8] = 100u << 16;
    data[28+8] = 102u << 16;
    c[0].pipeline = c[1].pipeline = 3;
    c[0].clut_to = 2047; c[1].clut_to = 0;
    c[0].clut_count = c[1].clut_count = 1;
    c[2].pipeline = 7;
    c[3].pipeline = 5; c[3].has_snapshot = c[3].indexed = true;
    c[3].prim_count = 2;
    c[4].pipeline = 4;
    for (unsigned i = 0; i < c.size(); ++i) {
        c[i].has_pages = true;
        c[i].transfer_id = i + 1;
    }
    c[2].transfer_id = 0;
    const auto build = [&](unsigned start = 0) {
        TransferPlan p;
        p.build(c, start, params, [&](unsigned off) { return data + off; }, nullptr);
        return p;
    };
    auto a = build();
    assert(a.end == 4 && a.slots == 2 && a.count == 2 && a.blocks.size() == 2 && a.sprites == 2);
    assert(a.writes.bits[0] == (1u << 3));
    assert(build(3).end == 3); // no snapshot within this slice
    c[0].clut_to = 21; c[1].clut_to = 22;
    auto b = build();
    assert(a.key == b.key && a.matches(b));
    for (unsigned scale = 1; scale <= 4; ++scale) {
        const unsigned stride = scale * scale * 256;
        assert(a.bytes(scale) == 2 * stride + 4096);
        std::vector<unsigned char> vram(104 * stride, 0), palette(2048 * 2048, 0), packed(a.bytes(scale));
        std::memset(vram.data()+100*stride, 1, stride);
        std::memset(vram.data()+102*stride, 2, stride);
        std::memset(palette.data()+2047*2048, 3, 2048);
        std::memset(palette.data(), 4, 2048);
        const auto copy = [&](bool hit, const TransferPlan &plan) {
            std::size_t total = 0;
            plan.copies(scale, [&](bool clut, unsigned off, std::size_t pos, unsigned n) {
                auto &mem = clut ? palette : vram;
                assert(pos == total && off + n <= mem.size() && pos + n <= packed.size());
                if (hit) std::memcpy(mem.data()+off, packed.data()+pos, n);
                else std::memcpy(packed.data()+pos, mem.data()+off, n);
                total += n;
            });
            assert(total == packed.size());
        };
        copy(false, a);
        std::fill(vram.begin(), vram.end(), 0);
        std::fill(palette.begin(), palette.end(), 0);
        copy(true, b);
        for (unsigned i = 0; i < vram.size(); ++i)
            assert(vram[i] == (i/stride == 100 ? 1 : i/stride == 102 ? 2 : 0));
        for (unsigned i = 0; i < palette.size(); ++i)
            assert(palette[i] == (i/2048 == 21 ? 3 : i/2048 == 22 ? 4 : 0));
    }
    c[1].transfer_id++;
    assert(!a.matches(build()));
    c[1].clut_to = 23;
    assert(build().end == 1);
    c[1].clut_to = 22;
    c[3].transfer_id = 0;
    assert(build().end == 2);
    c[3].transfer_id = 2;
    c[3].pipeline = 2;
    assert(build().end == 2);
    c[0].clut_count = 2048;
    assert(build().end == 0);
}

static void check_uploads() {
    std::vector<unsigned> tables(45056);
    std::vector<CmdDesc> c(1);
    c[0].transfer_id = 39;
    c[0].has_pages = true;
    unsigned params[64]{}, r[16]{};
    params[1] = params[3] = 1;
    r[0] = 16383;
    r[1] = 2;
    TransferPlan plan;
    for (unsigned psm : {0u, 19u, 20u}) {
        const unsigned w = psm == 0 ? 8 : psm == 19 ? 16 : 32, h = psm == 0 ? 8 : 16;
        r[2] = psm; r[5] = 2*w; r[7] = r[5]*h; r[10] = 2048/(w*h);
        const unsigned base = psm == 0 ? 0 : psm == 19 ? 20480 : 28672;
        tables[base+w] = psm == 20 ? 512 : 256;
        assert(TransferPlan::complete(r));
        plan.build(c, 0, params, [&](unsigned off){return r + off;}, tables.data());
        assert(plan.count == 2 && plan.blocks[0].first == 0 && plan.blocks[1].first == 16383);
        for (unsigned i : {2u,3u,4u,5u,6u,7u,9u,10u}) {
            r[i] ^= 1;
            assert(!TransferPlan::complete(r));
            r[i] ^= 1;
        }
        r[3] = 2048-w;
        assert(!TransferPlan::complete(r));
        r[3] = 0;
    }
}

// Reverse traversal must have the same observable result as executing the
// original writes in guest order. Include holes, a wrapped palette and the
// same physical destination in three successive commands.
static void check_replay() {
    for (unsigned scale : {1u, 2u, 3u, 4u}) {
        std::vector<TransferPlan> plans(9);
        for (unsigned i = 0; i < plans.size(); ++i) {
            auto &p = plans[i];
            p.blocks = {{i*3, 19}, {16360+i, 8}};
            p.count = 27;
            p.first_slot = (2041 + 3*i) & 2047;
            p.slots = 7;
        }
        std::vector<unsigned> expected(16384 + 2048, 0), actual(expected);
        auto write = [&](unsigned id, bool is_clut, unsigned off, std::size_t src, unsigned len, bool reverse) {
            const unsigned unit = is_clut ? 2048 : 256 * scale * scale;
            assert(off % unit == 0 && len && len % unit == 0);
            assert(src + len <= plans[id].bytes(scale));
            auto &memory = reverse ? actual : expected;
            for (unsigned i = 0; i < len; i += unit) {
                auto &cell = memory.at((is_clut ? 16384 : 0) + (off+i)/unit);
                if (reverse) assert(!cell);
                cell = (id+1) * 1000000 + src + i;
            }
        };
        for (unsigned i = 0; i < plans.size(); ++i)
            plans[i].copies(scale, [&](auto... span){ write(i, span..., false); });
        ReplayCoverage covered;
        for (int i = int(plans.size())-1; i >= 0; --i)
            covered.restore(plans[i], scale, [&](auto... span){ write(i, span..., true); });
        assert(actual == expected);
    }
}

static void check_block_liveness() {
    BlockLiveness live;
    assert(!live.is_dead(10));
    assert(!live.replace(10));
    assert(live.is_dead(10));
    assert(live.replace(10));  // second overwrite sees block already dead
    live.observe_block(10);
    assert(!live.is_dead(10));

    // Page-level observation revives all 32 blocks in the page.
    for (unsigned b = 64; b < 96; ++b) live.replace(b);
    PageBits pb;
    pb.bits[0] = 1ull << 2;  // page 2 -> blocks 64..95
    live.observe(pb);
    for (unsigned b = 64; b < 96; ++b) assert(!live.is_dead(b));

    // each_square_block enumerates touched blocks without marking them dead.
    std::vector<unsigned> tables(45056, 0);
    tables[0] = 0;         // (0,0) -> block offset 0
    tables[8] = 1u << 8;   // (8,0) -> block offset 1
    unsigned rec[16]{};
    rec[0] = 16383; rec[1] = 2; rec[2] = 0; rec[11] = 0; rec[12] = 0; rec[13] = 0; rec[14] = 2;
    std::vector<unsigned> touched;
    assert(BlockLiveness::each_square_block(rec, 2, tables.data(), [&](unsigned b) { touched.push_back(b); }));
    assert(touched.size() == 2 && touched[0] == 16383 && touched[1] == 0);
    // Partial upload dead check: only dead when ALL touched blocks are already dead.
    live.replace(16383);
    bool all_dead = true;
    BlockLiveness::each_square_block(rec, 2, tables.data(), [&](unsigned b) { all_dead &= live.is_dead(b); });
    assert(!all_dead);
    assert(!live.is_dead(0));  // partial check must not kill block 0
    live.replace(0);
    all_dead = true;
    BlockLiveness::each_square_block(rec, 2, tables.data(), [&](unsigned b) { all_dead &= live.is_dead(b); });
    assert(all_dead);
    // Invalid PSM or non-divisible square range must fail closed.
    rec[2] = 2;
    assert(!BlockLiveness::each_square_block(rec, 2, tables.data(), [&](unsigned) {}));
    rec[2] = 0;
    assert(!BlockLiveness::each_square_block(rec, 3, tables.data(), [&](unsigned) {}));
}

static void check_clut_liveness() {
    assert(ClutLiveness::write_mask(0u | (256u << 16)) == 0x0000FFFFu);
    assert(ClutLiveness::write_mask(0u | (512u << 16)) == 0xFFFFFFFFu);
    assert(ClutLiveness::write_mask(16u | (16u << 16)) == 0x00000002u);
    assert(ClutLiveness::write_mask(496u | (32u << 16)) == 0x80000001u);  // wraparound
    assert(ClutLiveness::write_mask(1u | (16u << 16)) == 0u);             // unaligned
    assert(ClutLiveness::write_mask(0u | (0u << 16)) == 0u);              // empty
    assert(ClutLiveness::setup_read_mask(0x13u, 0u) == 0x0000FFFFu);
    assert(ClutLiveness::setup_read_mask(0x14u, 5u) == (1u << 5));
    assert(ClutLiveness::setup_read_mask(0u, 0u) == 0u);

    // 1. Single-owner rebasing across 2048-slot wraparound:
    //    slot 2047 -> 0 (low 256) -> 1 (low 256) -> 2 (low 256).
    //    Only final slot 2 is live -> slots 0 and 1 must be eliminated, and
    //    slot 2 rebases its copy source directly to 2047 with exact 4-block obs.
    std::vector<CmdDesc> cmds(3);
    unsigned recs[3][12]{};
    const unsigned chain[3][2] = {{2047, 0}, {0, 1}, {1, 2}};
    for (unsigned i = 0; i < 3; ++i) {
        cmds[i].pipeline = 3;
        cmds[i].has_pages = true;
        cmds[i].clut_from = chain[i][0];
        cmds[i].clut_to = chain[i][1];
        cmds[i].clut_count = 1;
        cmds[i].read_pages.bits[0] = 1ull << 7;
        recs[i][0] = chain[i][0];
        recs[i][1] = chain[i][1];
        recs[i][2] = 500 + i * 8;  // cbp
        recs[i][3] = 0;            // PSMCT32
        recs[i][4] = 0;            // CSM1
        recs[i][6] = 1;            // 256-entry (4 blocks)
        recs[i][10] = 0u | (256u << 16);
    }
    ClutLiveness cl;
    cl.reset(cmds.size());
    for (std::size_t i = 0; i < cmds.size(); ++i) cl.forward_clut(i, cmds[i], recs[i]);
    assert(cl.valid);
    cl.finish_forward();
    assert(cl.rebased[0] == 2047 && cl.rebased[1] == 2047 && cl.rebased[2] == 2047);
    std::vector<unsigned> obs_b;
    unsigned obs_p = 0;
    unsigned out_from = 0;
    bool dead2 = cl.backward_clut(2, cmds[2], recs[2], out_from,
                                  [&](unsigned b) { obs_b.push_back(b); },
                                  [&](const PageBits &) { ++obs_p; });
    assert(!dead2 && out_from == 2047 && obs_p == 0);
    assert(obs_b.size() == 4 && obs_b[0] == 516 && obs_b[3] == 519);
    bool dead1 = cl.backward_clut(1, cmds[1], recs[1], out_from,
                                  [&](unsigned b) { obs_b.push_back(b); },
                                  [&](const PageBits &) { ++obs_p; });
    bool dead0 = cl.backward_clut(0, cmds[0], recs[0], out_from,
                                  [&](unsigned b) { obs_b.push_back(b); },
                                  [&](const PageBits &) { ++obs_p; });
    assert(dead1 && dead0 && obs_b.size() == 4);

    // 2. Multi-owner non-rebasing safety:
    //    slot 0 -> slot 1 (writes high bank 16 only) -> slot 2 (writes low 256).
    //    Preserved high banks of slot 2 are owned by BOTH slot 0 and slot 1, so
    //    slot 2 MUST NOT rebase and slot 1 MUST stay live.
    CmdDesc mcmds[2]{};
    unsigned mrecs[2][12]{};
    mcmds[0].pipeline = mcmds[1].pipeline = 3;
    mcmds[0].has_pages = mcmds[1].has_pages = true;
    mcmds[0].clut_from = 0; mcmds[0].clut_to = 1; mcmds[0].clut_count = 1;
    mcmds[1].clut_from = 1; mcmds[1].clut_to = 2; mcmds[1].clut_count = 1;
    mrecs[0][0] = 0; mrecs[0][1] = 1; mrecs[0][4] = 1; mrecs[0][10] = 256u | (16u << 16);
    mrecs[1][0] = 1; mrecs[1][1] = 2; mrecs[1][4] = 0; mrecs[1][10] = 0u | (256u << 16);
    cl.reset(2);
    cl.forward_clut(0, mcmds[0], mrecs[0]);
    cl.forward_clut(1, mcmds[1], mrecs[1]);
    assert(cl.valid);
    assert(cl.rebased[1] == ClutLiveness::kNoRebase);
    cl.finish_forward();
    obs_p = 0;
    assert(!cl.backward_clut(1, mcmds[1], mrecs[1], out_from, [&](unsigned) {}, [&](const PageBits &) { ++obs_p; }));
    assert(out_from == 1);
    assert(!cl.backward_clut(0, mcmds[0], mrecs[0], out_from, [&](unsigned) {}, [&](const PageBits &) { ++obs_p; }));
    assert(obs_p == 1);  // non-CSM1 falls back to page observation

    // 3. Duplicate slot destination in one submit invalidates liveness (fail closed).
    mcmds[1].clut_to = 1; mrecs[1][1] = 1;
    cl.reset(2);
    cl.forward_clut(0, mcmds[0], mrecs[0]);
    cl.forward_clut(1, mcmds[1], mrecs[1]);
    assert(!cl.valid);
}

int main() {
    check_shadow();
    check_slots();
    check_uploads();
    check_replay();
    check_block_liveness();
    check_clut_liveness();
    std::puts("COD3 shadow, transfer, liveness and palette guards passed");
}
