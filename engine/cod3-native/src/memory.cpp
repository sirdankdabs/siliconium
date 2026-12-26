#include "cod3/memory.hpp"
#include "cod3/dmac_vif_gif.hpp"
#include "cod3/gs.hpp"
#include "cod3/kernel_iop.hpp"
#include "cod3/vu.hpp"

#include <algorithm>
#include <cstdlib>
#include <cstring>

namespace cod3 {

namespace {

template <typename T>
inline T safe_load(const uint8_t* base, uint32_t off, uint32_t mask) noexcept {
    if (__builtin_expect(off <= (mask + 1u) - sizeof(T), 1)) {
        T v;
        std::memcpy(&v, base + off, sizeof(T));
        return v;
    }
    uint8_t tmp[sizeof(T)];
    for (size_t i = 0; i < sizeof(T); ++i) {
        tmp[i] = base[(off + static_cast<uint32_t>(i)) & mask];
    }
    T v;
    std::memcpy(&v, tmp, sizeof(T));
    return v;
}

template <typename T>
inline void safe_store(uint8_t* base, uint32_t off, uint32_t mask, T val) noexcept {
    if (__builtin_expect(off <= (mask + 1u) - sizeof(T), 1)) {
        std::memcpy(base + off, &val, sizeof(T));
        return;
    }
    uint8_t tmp[sizeof(T)];
    std::memcpy(tmp, &val, sizeof(T));
    for (size_t i = 0; i < sizeof(T); ++i) {
        base[(off + static_cast<uint32_t>(i)) & mask] = tmp[i];
    }
}

} // namespace

Memory::Memory() = default;

Memory::~Memory() {
    shutdown();
}

bool Memory::init() {
    if (!ee_ram_) {
        void* p = nullptr;
        if (posix_memalign(&p, 4096, EE_RAM_SIZE) != 0 || !p) {
            return false;
        }
        ee_ram_ = static_cast<uint8_t*>(p);
    }
    if (!iop_ram_) {
        void* p = nullptr;
        if (posix_memalign(&p, 4096, IOP_RAM_SIZE) != 0 || !p) {
            return false;
        }
        iop_ram_ = static_cast<uint8_t*>(p);
    }
    reset();
    return true;
}

void Memory::shutdown() {
    if (ee_ram_) {
        std::free(ee_ram_);
        ee_ram_ = nullptr;
    }
    if (iop_ram_) {
        std::free(iop_ram_);
        iop_ram_ = nullptr;
    }
}

void Memory::reset() {
    if (ee_ram_) {
        std::memset(ee_ram_, 0, EE_RAM_SIZE);
    }
    if (iop_ram_) {
        std::memset(iop_ram_, 0, IOP_RAM_SIZE);
    }
    std::memset(scratchpad_, 0, sizeof(scratchpad_));
    std::memset(code_page_has_jit_, 0, sizeof(code_page_has_jit_));
    for (uint32_t i = 0; i < EE_CODE_PAGES; ++i) {
        code_page_gen_[i] = 1;
    }
    global_code_gen_ = 1;
    mch_ricm_        = 0;
    mch_drd_         = 0;
    rdram_sdevid_    = 0;
}

void Memory::mark_page_has_jit(uint32_t paddr) noexcept {
    const uint32_t page = (paddr & EE_RAM_MASK) >> CODE_PAGE_SHIFT;
    code_page_has_jit_[page] = 1;
}

void Memory::clear_all_jit_marks() noexcept {
    std::memset(code_page_has_jit_, 0, sizeof(code_page_has_jit_));
}

void Memory::invalidate_code_page(uint32_t paddr) noexcept {
    const uint32_t page = (paddr & EE_RAM_MASK) >> CODE_PAGE_SHIFT;
    code_page_gen_[page]++;
    global_code_gen_++;
}

void Memory::invalidate_code_range(uint32_t paddr, uint32_t byte_len) noexcept {
    if (byte_len == 0) return;
    const uint32_t start_off  = paddr & EE_RAM_MASK;
    const uint64_t end_u64    = static_cast<uint64_t>(start_off) + static_cast<uint64_t>(byte_len) - 1ULL;
    const uint32_t end_off    = static_cast<uint32_t>(std::min<uint64_t>(EE_RAM_SIZE - 1u, end_u64));
    const uint32_t first_page = start_off >> CODE_PAGE_SHIFT;
    const uint32_t last_page  = end_off >> CODE_PAGE_SHIFT;
    bool bumped = false;
    for (uint32_t p = first_page; p <= last_page; ++p) {
        if (code_page_has_jit_[p]) {
            code_page_gen_[p]++;
            bumped = true;
        }
    }
    if (bumped) {
        global_code_gen_++;
    }
}

void Memory::invalidate_all_code() noexcept {
    for (uint32_t i = 0; i < EE_CODE_PAGES; ++i) {
        code_page_gen_[i]++;
    }
    global_code_gen_++;
}

uint8_t* Memory::dma_ptr(uint32_t addr, bool spr) noexcept {
    if (spr || is_scratchpad_va(addr)) {
        return scratchpad_ + (addr & EE_SCRATCHPAD_MASK);
    }
    if (!ee_ram_) return nullptr;
    return ee_ram_ + (addr & EE_RAM_MASK);
}

const uint8_t* Memory::dma_ptr(uint32_t addr, bool spr) const noexcept {
    if (spr || is_scratchpad_va(addr)) {
        return scratchpad_ + (addr & EE_SCRATCHPAD_MASK);
    }
    if (!ee_ram_) return nullptr;
    return ee_ram_ + (addr & EE_RAM_MASK);
}

void Memory::write_ram_bulk(uint32_t paddr, const void* src, size_t len) {
    if (!ee_ram_ || !src || len == 0) return;
    const uint32_t off = paddr & EE_RAM_MASK;
    const size_t avail = EE_RAM_SIZE - off;
    const size_t copy_len = std::min(len, avail);
    std::memcpy(ee_ram_ + off, src, copy_len);
    invalidate_code_range(off, static_cast<uint32_t>(copy_len));
}

void Memory::read_ram_bulk(uint32_t paddr, void* dst, size_t len) const {
    if (!ee_ram_ || !dst || len == 0) return;
    const uint32_t off = paddr & EE_RAM_MASK;
    const size_t avail = EE_RAM_SIZE - off;
    const size_t copy_len = std::min(len, avail);
    std::memcpy(dst, ee_ram_ + off, copy_len);
}

// ============================================================================
// Typed Reads
// ============================================================================

uint8_t Memory::read8(uint32_t va) {
    if (is_main_ram_va(va)) {
        return ee_ram_[va & EE_RAM_MASK];
    }
    if (is_scratchpad_va(va)) {
        return scratchpad_[va & EE_SCRATCHPAD_MASK];
    }
    const uint32_t paddr = va & 0x1FFFFFFFu;
    if (paddr >= 0x11000000u && paddr < 0x11010000u) {
        if (machine_) {
            if (paddr < 0x11004000u && machine_->vu0_state) {
                return machine_->vu0_state->micro_mem[paddr & (VU0_CODE_SIZE - 1u)];
            }
            if (paddr < 0x11008000u && machine_->vu0_state) {
                return machine_->vu0_state->data_mem[paddr & (VU0_DATA_SIZE - 1u)];
            }
            if (paddr < 0x1100C000u && machine_->vu1_state) {
                machine_->sync_mtvu();
                return machine_->vu1_state->micro_mem[paddr & (VU1_CODE_SIZE - 1u)];
            }
            if (machine_->vu1_state) {
                machine_->sync_mtvu();
                return machine_->vu1_state->data_mem[paddr & (VU1_DATA_SIZE - 1u)];
            }
        }
        return 0;
    }
    if (paddr >= 0x1C000000u && paddr < 0x1C200000u) {
        return iop_ram_[paddr & IOP_RAM_MASK];
    }
    const uint32_t w = read_io32(paddr & ~3u);
    return static_cast<uint8_t>((w >> ((paddr & 3u) * 8u)) & 0xFFu);
}

uint16_t Memory::read16(uint32_t va) {
    if (is_main_ram_va(va)) {
        return safe_load<uint16_t>(ee_ram_, va & EE_RAM_MASK, EE_RAM_MASK);
    }
    if (is_scratchpad_va(va)) {
        return safe_load<uint16_t>(scratchpad_, va & EE_SCRATCHPAD_MASK, EE_SCRATCHPAD_MASK);
    }
    const uint32_t paddr = va & 0x1FFFFFFFu;
    if (paddr >= 0x11000000u && paddr < 0x11010000u) {
        if (machine_) {
            if (paddr < 0x11004000u && machine_->vu0_state) {
                return safe_load<uint16_t>(machine_->vu0_state->micro_mem, paddr & (VU0_CODE_SIZE - 1u), VU0_CODE_SIZE - 1u);
            } else if (paddr < 0x11008000u && machine_->vu0_state) {
                return safe_load<uint16_t>(machine_->vu0_state->data_mem, paddr & (VU0_DATA_SIZE - 1u), VU0_DATA_SIZE - 1u);
            } else if (paddr < 0x1100C000u && machine_->vu1_state) {
                machine_->sync_mtvu();
                return safe_load<uint16_t>(machine_->vu1_state->micro_mem, paddr & (VU1_CODE_SIZE - 1u), VU1_CODE_SIZE - 1u);
            } else if (machine_->vu1_state) {
                machine_->sync_mtvu();
                return safe_load<uint16_t>(machine_->vu1_state->data_mem, paddr & (VU1_DATA_SIZE - 1u), VU1_DATA_SIZE - 1u);
            }
        }
        return 0;
    }
    if (paddr >= 0x1C000000u && paddr < 0x1C200000u) {
        return safe_load<uint16_t>(iop_ram_, paddr & IOP_RAM_MASK, IOP_RAM_MASK);
    }
    const uint32_t w = read_io32(paddr & ~3u);
    return static_cast<uint16_t>((w >> ((paddr & 2u) * 8u)) & 0xFFFFu);
}

uint32_t Memory::read32(uint32_t va) {
    if (is_main_ram_va(va)) {
        return safe_load<uint32_t>(ee_ram_, va & EE_RAM_MASK, EE_RAM_MASK);
    }
    if (is_scratchpad_va(va)) {
        return safe_load<uint32_t>(scratchpad_, va & EE_SCRATCHPAD_MASK, EE_SCRATCHPAD_MASK);
    }
    const uint32_t paddr = va & 0x1FFFFFFFu;
    if (paddr >= 0x11000000u && paddr < 0x11010000u) {
        if (machine_) {
            if (paddr < 0x11004000u && machine_->vu0_state) {
                return safe_load<uint32_t>(machine_->vu0_state->micro_mem, paddr & (VU0_CODE_SIZE - 1u), VU0_CODE_SIZE - 1u);
            } else if (paddr < 0x11008000u && machine_->vu0_state) {
                return safe_load<uint32_t>(machine_->vu0_state->data_mem, paddr & (VU0_DATA_SIZE - 1u), VU0_DATA_SIZE - 1u);
            } else if (paddr < 0x1100C000u && machine_->vu1_state) {
                machine_->sync_mtvu();
                return safe_load<uint32_t>(machine_->vu1_state->micro_mem, paddr & (VU1_CODE_SIZE - 1u), VU1_CODE_SIZE - 1u);
            } else if (machine_->vu1_state) {
                machine_->sync_mtvu();
                return safe_load<uint32_t>(machine_->vu1_state->data_mem, paddr & (VU1_DATA_SIZE - 1u), VU1_DATA_SIZE - 1u);
            }
        }
        return 0;
    }
    if (paddr >= 0x1C000000u && paddr < 0x1C200000u) {
        return safe_load<uint32_t>(iop_ram_, paddr & IOP_RAM_MASK, IOP_RAM_MASK);
    }
    return read_io32(paddr);
}

uint64_t Memory::read64(uint32_t va) {
    if (is_main_ram_va(va)) {
        return safe_load<uint64_t>(ee_ram_, va & EE_RAM_MASK, EE_RAM_MASK);
    }
    if (is_scratchpad_va(va)) {
        return safe_load<uint64_t>(scratchpad_, va & EE_SCRATCHPAD_MASK, EE_SCRATCHPAD_MASK);
    }
    const uint32_t paddr = va & 0x1FFFFFFFu;
    if (paddr >= 0x11000000u && paddr < 0x11010000u) {
        if (machine_) {
            if (paddr < 0x11004000u && machine_->vu0_state) {
                return safe_load<uint64_t>(machine_->vu0_state->micro_mem, paddr & (VU0_CODE_SIZE - 1u), VU0_CODE_SIZE - 1u);
            } else if (paddr < 0x11008000u && machine_->vu0_state) {
                return safe_load<uint64_t>(machine_->vu0_state->data_mem, paddr & (VU0_DATA_SIZE - 1u), VU0_DATA_SIZE - 1u);
            } else if (paddr < 0x1100C000u && machine_->vu1_state) {
                machine_->sync_mtvu();
                return safe_load<uint64_t>(machine_->vu1_state->micro_mem, paddr & (VU1_CODE_SIZE - 1u), VU1_CODE_SIZE - 1u);
            } else if (machine_->vu1_state) {
                machine_->sync_mtvu();
                return safe_load<uint64_t>(machine_->vu1_state->data_mem, paddr & (VU1_DATA_SIZE - 1u), VU1_DATA_SIZE - 1u);
            }
        }
        return 0;
    }
    if (paddr >= 0x1C000000u && paddr < 0x1C200000u) {
        return safe_load<uint64_t>(iop_ram_, paddr & IOP_RAM_MASK, IOP_RAM_MASK);
    }
    return read_io64(paddr);
}

QWord Memory::read128(uint32_t va) {
    // R5900 LQ / LQC2 hardware aligns addresses to 16-byte boundaries
    const uint32_t aligned = va & ~15u;
    if (is_main_ram_va(aligned)) {
        QWord q;
        std::memcpy(&q, ee_ram_ + (aligned & EE_RAM_MASK), sizeof(q));
        return q;
    }
    if (is_scratchpad_va(aligned)) {
        QWord q;
        std::memcpy(&q, scratchpad_ + (aligned & EE_SCRATCHPAD_MASK), sizeof(q));
        return q;
    }
    const uint32_t paddr = aligned & 0x1FFFFFFFu;
    if (paddr >= 0x11000000u && paddr < 0x11010000u) {
        QWord q = QWord::zero();
        if (machine_) {
            if (paddr < 0x11004000u && machine_->vu0_state) {
                std::memcpy(&q, machine_->vu0_state->micro_mem + (paddr & (VU0_CODE_SIZE - 1u)), 16);
            } else if (paddr < 0x11008000u && machine_->vu0_state) {
                std::memcpy(&q, machine_->vu0_state->data_mem + (paddr & (VU0_DATA_SIZE - 1u)), 16);
            } else if (paddr < 0x1100C000u && machine_->vu1_state) {
                machine_->sync_mtvu();
                std::memcpy(&q, machine_->vu1_state->micro_mem + (paddr & (VU1_CODE_SIZE - 1u)), 16);
            } else if (machine_->vu1_state) {
                machine_->sync_mtvu();
                std::memcpy(&q, machine_->vu1_state->data_mem + (paddr & (VU1_DATA_SIZE - 1u)), 16);
            }
        }
        return q;
    }
    if (paddr >= 0x1C000000u && paddr < 0x1C200000u) {
        QWord q;
        std::memcpy(&q, iop_ram_ + (paddr & IOP_RAM_MASK), sizeof(q));
        return q;
    }
    return read_io128(paddr);
}

// ============================================================================
// Typed Writes
// ============================================================================

void Memory::write8(uint32_t va, uint8_t val) {
    if (is_main_ram_va(va)) {
        const uint32_t off = va & EE_RAM_MASK;
        ee_ram_[off] = val;
        touch_code_page(off);
        return;
    }
    if (is_scratchpad_va(va)) {
        scratchpad_[va & EE_SCRATCHPAD_MASK] = val;
        return;
    }
    const uint32_t paddr = va & 0x1FFFFFFFu;
    if (paddr >= 0x11000000u && paddr < 0x11010000u) {
        if (machine_) {
            if (paddr < 0x11004000u && machine_->vu0_state) {
                machine_->vu0_state->micro_mem[paddr & (VU0_CODE_SIZE - 1u)] = val;
                machine_->vu0_state->micro_gen++;
            } else if (paddr < 0x11008000u && machine_->vu0_state) {
                machine_->vu0_state->data_mem[paddr & (VU0_DATA_SIZE - 1u)] = val;
            } else if (paddr < 0x1100C000u && machine_->vu1_state) {
                machine_->sync_mtvu();
                machine_->vu1_state->micro_mem[paddr & (VU1_CODE_SIZE - 1u)] = val;
                machine_->vu1_state->micro_gen++;
            } else if (machine_->vu1_state) {
                machine_->sync_mtvu();
                machine_->vu1_state->data_mem[paddr & (VU1_DATA_SIZE - 1u)] = val;
            }
        }
        return;
    }
    if (paddr >= 0x1C000000u && paddr < 0x1C200000u) {
        iop_ram_[paddr & IOP_RAM_MASK] = val;
        return;
    }
    write_io32(paddr & ~3u, static_cast<uint32_t>(val) << ((paddr & 3u) * 8u));
}

void Memory::write16(uint32_t va, uint16_t val) {
    if (is_main_ram_va(va)) {
        const uint32_t off = va & EE_RAM_MASK;
        safe_store<uint16_t>(ee_ram_, off, EE_RAM_MASK, val);
        touch_code_page(off);
        const uint32_t end_off = (off + 1u) & EE_RAM_MASK;
        if ((end_off >> CODE_PAGE_SHIFT) != (off >> CODE_PAGE_SHIFT)) {
            touch_code_page(end_off);
        }
        return;
    }
    if (is_scratchpad_va(va)) {
        safe_store<uint16_t>(scratchpad_, va & EE_SCRATCHPAD_MASK, EE_SCRATCHPAD_MASK, val);
        return;
    }
    const uint32_t paddr = va & 0x1FFFFFFFu;
    if (paddr >= 0x11000000u && paddr < 0x11010000u) {
        if (machine_) {
            if (paddr < 0x11004000u && machine_->vu0_state) {
                safe_store<uint16_t>(machine_->vu0_state->micro_mem, paddr & (VU0_CODE_SIZE - 1u), VU0_CODE_SIZE - 1u, val);
                machine_->vu0_state->micro_gen++;
            } else if (paddr < 0x11008000u && machine_->vu0_state) {
                safe_store<uint16_t>(machine_->vu0_state->data_mem, paddr & (VU0_DATA_SIZE - 1u), VU0_DATA_SIZE - 1u, val);
            } else if (paddr < 0x1100C000u && machine_->vu1_state) {
                machine_->sync_mtvu();
                safe_store<uint16_t>(machine_->vu1_state->micro_mem, paddr & (VU1_CODE_SIZE - 1u), VU1_CODE_SIZE - 1u, val);
                machine_->vu1_state->micro_gen++;
            } else if (machine_->vu1_state) {
                machine_->sync_mtvu();
                safe_store<uint16_t>(machine_->vu1_state->data_mem, paddr & (VU1_DATA_SIZE - 1u), VU1_DATA_SIZE - 1u, val);
            }
        }
        return;
    }
    if (paddr >= 0x1C000000u && paddr < 0x1C200000u) {
        safe_store<uint16_t>(iop_ram_, paddr & IOP_RAM_MASK, IOP_RAM_MASK, val);
        return;
    }
    write_io32(paddr & ~3u, static_cast<uint32_t>(val) << ((paddr & 2u) * 8u));
}

void Memory::write32(uint32_t va, uint32_t val) {
    if (is_main_ram_va(va)) {
        const uint32_t off = va & EE_RAM_MASK;
        safe_store<uint32_t>(ee_ram_, off, EE_RAM_MASK, val);
        touch_code_page(off);
        const uint32_t end_off = (off + 3u) & EE_RAM_MASK;
        if ((end_off >> CODE_PAGE_SHIFT) != (off >> CODE_PAGE_SHIFT)) {
            touch_code_page(end_off);
        }
        return;
    }
    if (is_scratchpad_va(va)) {
        safe_store<uint32_t>(scratchpad_, va & EE_SCRATCHPAD_MASK, EE_SCRATCHPAD_MASK, val);
        return;
    }
    const uint32_t paddr = va & 0x1FFFFFFFu;
    if (paddr >= 0x11000000u && paddr < 0x11010000u) {
        if (machine_) {
            if (paddr < 0x11004000u && machine_->vu0_state) {
                safe_store<uint32_t>(machine_->vu0_state->micro_mem, paddr & (VU0_CODE_SIZE - 1u), VU0_CODE_SIZE - 1u, val);
                machine_->vu0_state->micro_gen++;
            } else if (paddr < 0x11008000u && machine_->vu0_state) {
                safe_store<uint32_t>(machine_->vu0_state->data_mem, paddr & (VU0_DATA_SIZE - 1u), VU0_DATA_SIZE - 1u, val);
            } else if (paddr < 0x1100C000u && machine_->vu1_state) {
                machine_->sync_mtvu();
                safe_store<uint32_t>(machine_->vu1_state->micro_mem, paddr & (VU1_CODE_SIZE - 1u), VU1_CODE_SIZE - 1u, val);
                machine_->vu1_state->micro_gen++;
            } else if (machine_->vu1_state) {
                machine_->sync_mtvu();
                safe_store<uint32_t>(machine_->vu1_state->data_mem, paddr & (VU1_DATA_SIZE - 1u), VU1_DATA_SIZE - 1u, val);
            }
        }
        return;
    }
    if (paddr >= 0x1C000000u && paddr < 0x1C200000u) {
        safe_store<uint32_t>(iop_ram_, paddr & IOP_RAM_MASK, IOP_RAM_MASK, val);
        return;
    }
    write_io32(paddr, val);
}

void Memory::write64(uint32_t va, uint64_t val) {
    if (is_main_ram_va(va)) {
        const uint32_t off = va & EE_RAM_MASK;
        safe_store<uint64_t>(ee_ram_, off, EE_RAM_MASK, val);
        touch_code_page(off);
        const uint32_t end_off = (off + 7u) & EE_RAM_MASK;
        if ((end_off >> CODE_PAGE_SHIFT) != (off >> CODE_PAGE_SHIFT)) {
            touch_code_page(end_off);
        }
        return;
    }
    if (is_scratchpad_va(va)) {
        safe_store<uint64_t>(scratchpad_, va & EE_SCRATCHPAD_MASK, EE_SCRATCHPAD_MASK, val);
        return;
    }
    const uint32_t paddr = va & 0x1FFFFFFFu;
    if (paddr >= 0x11000000u && paddr < 0x11010000u) {
        if (machine_) {
            if (paddr < 0x11004000u && machine_->vu0_state) {
                safe_store<uint64_t>(machine_->vu0_state->micro_mem, paddr & (VU0_CODE_SIZE - 1u), VU0_CODE_SIZE - 1u, val);
                machine_->vu0_state->micro_gen++;
            } else if (paddr < 0x11008000u && machine_->vu0_state) {
                safe_store<uint64_t>(machine_->vu0_state->data_mem, paddr & (VU0_DATA_SIZE - 1u), VU0_DATA_SIZE - 1u, val);
            } else if (paddr < 0x1100C000u && machine_->vu1_state) {
                machine_->sync_mtvu();
                safe_store<uint64_t>(machine_->vu1_state->micro_mem, paddr & (VU1_CODE_SIZE - 1u), VU1_CODE_SIZE - 1u, val);
                machine_->vu1_state->micro_gen++;
            } else if (machine_->vu1_state) {
                machine_->sync_mtvu();
                safe_store<uint64_t>(machine_->vu1_state->data_mem, paddr & (VU1_DATA_SIZE - 1u), VU1_DATA_SIZE - 1u, val);
            }
        }
        return;
    }
    if (paddr >= 0x1C000000u && paddr < 0x1C200000u) {
        safe_store<uint64_t>(iop_ram_, paddr & IOP_RAM_MASK, IOP_RAM_MASK, val);
        return;
    }
    write_io64(paddr, val);
}

void Memory::write128(uint32_t va, const QWord& val) {
    // R5900 SQ / SQC2 hardware aligns addresses to 16-byte boundaries
    const uint32_t aligned = va & ~15u;
    if (is_main_ram_va(aligned)) {
        const uint32_t off = aligned & EE_RAM_MASK;
        std::memcpy(ee_ram_ + off, &val, sizeof(val));
        touch_code_page(off);
        return;
    }
    if (is_scratchpad_va(aligned)) {
        std::memcpy(scratchpad_ + (aligned & EE_SCRATCHPAD_MASK), &val, sizeof(val));
        return;
    }
    const uint32_t paddr = aligned & 0x1FFFFFFFu;
    if (paddr >= 0x11000000u && paddr < 0x11010000u) {
        if (machine_) {
            if (paddr < 0x11004000u && machine_->vu0_state) {
                std::memcpy(machine_->vu0_state->micro_mem + (paddr & (VU0_CODE_SIZE - 1u)), &val, 16);
                machine_->vu0_state->micro_gen++;
            } else if (paddr < 0x11008000u && machine_->vu0_state) {
                std::memcpy(machine_->vu0_state->data_mem + (paddr & (VU0_DATA_SIZE - 1u)), &val, 16);
            } else if (paddr < 0x1100C000u && machine_->vu1_state) {
                machine_->sync_mtvu();
                std::memcpy(machine_->vu1_state->micro_mem + (paddr & (VU1_CODE_SIZE - 1u)), &val, 16);
                machine_->vu1_state->micro_gen++;
            } else if (machine_->vu1_state) {
                machine_->sync_mtvu();
                std::memcpy(machine_->vu1_state->data_mem + (paddr & (VU1_DATA_SIZE - 1u)), &val, 16);
            }
        }
        return;
    }
    if (paddr >= 0x1C000000u && paddr < 0x1C200000u) {
        std::memcpy(iop_ram_ + (paddr & IOP_RAM_MASK), &val, sizeof(val));
        return;
    }
    write_io128(paddr, val);
}

// ============================================================================
// I/O Register Dispatch (Timers, IPU, GIF, VIF, DMAC, INTC, SBUS/SIF, GS)
// ============================================================================

uint32_t Memory::read_io32(uint32_t paddr) {
    if (!machine_) return 0;

    // EE Timers T0..T3: 0x10000000 .. 0x10001FFF
    if (paddr >= 0x10000000u && paddr < 0x10002000u) {
        return machine_->kernel ? machine_->kernel->read_timer_reg(paddr) : 0u;
    }
    // IPU registers: 0x10002000 .. 0x1000203F
    if (paddr >= 0x10002000u && paddr < 0x10002100u) {
        if (!machine_->ipu) return 0u;
        const uint64_t v = machine_->ipu->read_reg(paddr & ~7u);
        return (paddr & 4u) ? static_cast<uint32_t>(v >> 32) : static_cast<uint32_t>(v);
    }
    // GIF registers: 0x10003000 .. 0x100030FF
    if (paddr >= 0x10003000u && paddr < 0x10003100u) {
        return machine_->gif ? machine_->gif->read_reg(paddr) : 0u;
    }
    // VIF0 registers: 0x10003800 .. 0x10003BFF
    if (paddr >= 0x10003800u && paddr < 0x10003C00u) {
        return machine_->vif0 ? machine_->vif0->read_reg(paddr) : 0u;
    }
    // VIF1 registers: 0x10003C00 .. 0x10003FFF
    if (paddr >= 0x10003C00u && paddr < 0x10004000u) {
        return machine_->vif1 ? machine_->vif1->read_reg(paddr) : 0u;
    }
    // DMAC registers: 0x10008000 .. 0x1000EFFF, plus D_ENABLER (0x1000F520) / D_ENABLEW (0x1000F590)
    if ((paddr >= 0x10008000u && paddr < 0x1000F000u) ||
        paddr == 0x1000F520u || paddr == 0x1000F590u) {
        return machine_->dmac ? machine_->dmac->read_reg(paddr) : 0u;
    }
    // INTC registers: 0x1000F000 .. 0x1000F01F
    if (paddr >= 0x1000F000u && paddr < 0x1000F020u) {
        return machine_->kernel ? machine_->kernel->read_intc_reg(paddr) : 0u;
    }
    // SBUS / SIF registers: 0x1000F200 .. 0x1000F2FF
    if (paddr >= 0x1000F200u && paddr < 0x1000F300u) {
        return machine_->iop ? machine_->iop->read_sif_reg(paddr) : 0u;
    }
    // RDRAM / MCH registers: 0x1000F430 / 0x1000F440
    if (paddr == 0x1000F430u) return mch_ricm_;
    if (paddr == 0x1000F440u) {
        if (((mch_ricm_ >> 6) & 0xFu) == 0x5u) {
            // MCH_DRD RDRAM config probe
            return (mch_ricm_ & 0xFu) == 0u ? 0x0000001Fu : 0u;
        }
        return mch_drd_;
    }
    // GS Privileged registers: 0x12000000 .. 0x12001FFF
    if (paddr >= 0x12000000u && paddr < 0x12002000u) {
        if (!machine_->gs) return 0u;
        const uint32_t reg_off = (paddr - 0x12000000u) & ~7u;
        const uint64_t v = machine_->gs->read_priv(reg_off);
        return (paddr & 4u) ? static_cast<uint32_t>(v >> 32) : static_cast<uint32_t>(v);
    }
    return 0u;
}

uint64_t Memory::read_io64(uint32_t paddr) {
    if (!machine_) return 0;

    if (paddr >= 0x10002000u && paddr < 0x10002100u) {
        return machine_->ipu ? machine_->ipu->read_reg(paddr) : 0ULL;
    }
    if (paddr >= 0x12000000u && paddr < 0x12002000u) {
        return machine_->gs ? machine_->gs->read_priv(paddr - 0x12000000u) : 0ULL;
    }
    const uint64_t lo = read_io32(paddr);
    const uint64_t hi = read_io32(paddr + 4u);
    return lo | (hi << 32);
}

QWord Memory::read_io128(uint32_t paddr) {
    QWord q = QWord::zero();
    if (!machine_) return q;

    // IPU_OUT_FIFO: 0x10007000
    if (paddr >= 0x10007000u && paddr < 0x10007010u) {
        if (machine_->ipu) {
            machine_->ipu->read_out_fifo(q.u8, 1);
        }
        return q;
    }
    q.u64[0] = read_io64(paddr);
    q.u64[1] = read_io64(paddr + 8u);
    return q;
}

void Memory::write_io32(uint32_t paddr, uint32_t val) {
    if (!machine_) return;

    // EE Timers T0..T3
    if (paddr >= 0x10000000u && paddr < 0x10002000u) {
        if (machine_->kernel) machine_->kernel->write_timer_reg(paddr, val);
        return;
    }
    // IPU registers
    if (paddr >= 0x10002000u && paddr < 0x10002100u) {
        if (machine_->ipu) machine_->ipu->write_reg(paddr, val);
        return;
    }
    // GIF registers
    if (paddr >= 0x10003000u && paddr < 0x10003100u) {
        if (machine_->gif) machine_->gif->write_reg(paddr, val);
        return;
    }
    // VIF0 / VIF1 registers
    if (paddr >= 0x10003800u && paddr < 0x10003C00u) {
        if (machine_->vif0) machine_->vif0->write_reg(paddr, val);
        return;
    }
    if (paddr >= 0x10003C00u && paddr < 0x10004000u) {
        if (machine_->vif1) machine_->vif1->write_reg(paddr, val);
        return;
    }
    // VIF0 / VIF1 FIFOs (32-bit write)
    if (paddr >= 0x10004000u && paddr < 0x10005000u) {
        if (machine_->vif0) machine_->vif0->write_fifo(&val, 1);
        return;
    }
    if (paddr >= 0x10005000u && paddr < 0x10006000u) {
        if (machine_->vif1) machine_->vif1->write_fifo(&val, 1);
        return;
    }
    // DMAC registers
    if ((paddr >= 0x10008000u && paddr < 0x1000F000u) ||
        paddr == 0x1000F520u || paddr == 0x1000F590u) {
        if (machine_->dmac) machine_->dmac->write_reg(paddr, val);
        return;
    }
    // INTC registers
    if (paddr >= 0x1000F000u && paddr < 0x1000F020u) {
        if (machine_->kernel) machine_->kernel->write_intc_reg(paddr, val);
        return;
    }
    // SBUS / SIF registers
    if (paddr >= 0x1000F200u && paddr < 0x1000F300u) {
        if (machine_->iop) machine_->iop->write_sif_reg(paddr, val);
        return;
    }
    // MCH / RDRAM
    if (paddr == 0x1000F430u) {
        if ((((val >> 16) & 0xFFFu) == 0x21u) && (((val >> 6) & 0xFu) == 1u) &&
            (((mch_drd_ >> 7) & 1u) == 0u)) {
            rdram_sdevid_++;
        }
        mch_ricm_ = val & ~0x80000000u;
        return;
    }
    if (paddr == 0x1000F440u) {
        mch_drd_ = val;
        return;
    }
    // GS Privileged registers (32-bit half write)
    if (paddr >= 0x12000000u && paddr < 0x12002000u) {
        if (machine_->gs) {
            const uint32_t reg_off = (paddr - 0x12000000u) & ~7u;
            uint64_t cur = machine_->gs->read_priv(reg_off);
            if (paddr & 4u) {
                cur = (cur & 0x00000000FFFFFFFFULL) | (static_cast<uint64_t>(val) << 32);
            } else {
                cur = (cur & 0xFFFFFFFF00000000ULL) | static_cast<uint64_t>(val);
            }
            machine_->gs->write_priv(reg_off, cur);
        }
        return;
    }
}

void Memory::write_io64(uint32_t paddr, uint64_t val) {
    if (!machine_) return;

    if (paddr >= 0x10002000u && paddr < 0x10002100u) {
        if (machine_->ipu) machine_->ipu->write_reg(paddr, val);
        return;
    }
    if (paddr >= 0x10004000u && paddr < 0x10005000u) {
        if (machine_->vif0) {
            uint32_t w[2] = {static_cast<uint32_t>(val), static_cast<uint32_t>(val >> 32)};
            machine_->vif0->write_fifo(w, 2);
        }
        return;
    }
    if (paddr >= 0x10005000u && paddr < 0x10006000u) {
        if (machine_->vif1) {
            uint32_t w[2] = {static_cast<uint32_t>(val), static_cast<uint32_t>(val >> 32)};
            machine_->vif1->write_fifo(w, 2);
        }
        return;
    }
    if (paddr >= 0x12000000u && paddr < 0x12002000u) {
        if (machine_->gs) machine_->gs->write_priv(paddr - 0x12000000u, val);
        return;
    }
    write_io32(paddr, static_cast<uint32_t>(val));
}

void Memory::write_io128(uint32_t paddr, const QWord& val) {
    if (!machine_) return;

    // VIF0 FIFO: 0x10004000
    if (paddr >= 0x10004000u && paddr < 0x10005000u) {
        if (machine_->vif0) machine_->vif0->write_fifo128(val);
        return;
    }
    // VIF1 FIFO: 0x10005000
    if (paddr >= 0x10005000u && paddr < 0x10006000u) {
        if (machine_->vif1) machine_->vif1->write_fifo128(val);
        return;
    }
    // GIF FIFO: 0x10006000
    if (paddr >= 0x10006000u && paddr < 0x10007000u) {
        if (machine_->gif) machine_->gif->write_fifo128(val);
        return;
    }
    // IPU_IN_FIFO: 0x10007010
    if (paddr >= 0x10007010u && paddr < 0x10007020u) {
        if (machine_->ipu) machine_->ipu->write_in_fifo(val.u8, 1);
        return;
    }
    write_io64(paddr, val.u64[0]);
}

// ============================================================================
// Static Slowpath Entry Points for ARM64 JIT
// ============================================================================

uint8_t  Memory::jit_read8(Memory* mem, uint32_t va)               { return mem->read8(va); }
uint16_t Memory::jit_read16(Memory* mem, uint32_t va)              { return mem->read16(va); }
uint32_t Memory::jit_read32(Memory* mem, uint32_t va)              { return mem->read32(va); }
uint64_t Memory::jit_read64(Memory* mem, uint32_t va)              { return mem->read64(va); }
void     Memory::jit_read128(Memory* mem, uint32_t va, QWord* out) { *out = mem->read128(va); }

void Memory::jit_write8(Memory* mem, uint32_t va, uint8_t val)         { mem->write8(va, val); }
void Memory::jit_write16(Memory* mem, uint32_t va, uint16_t val)       { mem->write16(va, val); }
void Memory::jit_write32(Memory* mem, uint32_t va, uint32_t val)       { mem->write32(va, val); }
void Memory::jit_write64(Memory* mem, uint32_t va, uint64_t val)       { mem->write64(va, val); }
void Memory::jit_write128(Memory* mem, uint32_t va, const QWord* val)  { mem->write128(va, *val); }

} // namespace cod3
