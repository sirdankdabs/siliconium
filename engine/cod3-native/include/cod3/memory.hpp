#pragma once

#include "cod3/types.hpp"

#include <cstddef>
#include <cstdint>

namespace cod3 {

// ============================================================================
// PS2 Emotion Engine Memory Subsystem & Bus Dispatch
//   - 32 MiB Main EE RAM (cached 0x00000000, uncached 0x20000000,
//     UCAB 0x30100000, KSEG0 0x80000000, KSEG1 0xA0000000)
//   - 16 KiB Scratchpad RAM (0x70000000 .. 0x70003FFF)
//   - 2 MiB IOP RAM (accessed by IOP/SIF HLE)
//   - 4 KiB code-page dirty generation array (8192 entries) + global generation
//     for O(1) ARM64 JIT self-modifying code / overlay invalidation
//   - Full EE I/O register dispatch (Timers, IPU, GIF, VIF0/1, DMAC, INTC,
//     SBUS/SIF, VU0/VU1 memory-mapped space, GS privileged registers)
// ============================================================================

class Memory {
public:
    Memory();
    ~Memory();

    Memory(const Memory&) = delete;
    Memory& operator=(const Memory&) = delete;

    bool init();
    void shutdown();
    void reset();
    void attach(Machine* machine) noexcept { machine_ = machine; }

    // Direct pointers for ARM64 JIT inline RAM fastpath & DMAC
    uint8_t*       ram() noexcept { return ee_ram_; }
    const uint8_t* ram() const noexcept { return ee_ram_; }

    uint8_t*       scratchpad() noexcept { return scratchpad_; }
    const uint8_t* scratchpad() const noexcept { return scratchpad_; }

    uint8_t*       iop_ram() noexcept { return iop_ram_; }
    const uint8_t* iop_ram() const noexcept { return iop_ram_; }

    uint32_t*       code_page_gen() noexcept { return code_page_gen_; }
    const uint32_t* code_page_gen() const noexcept { return code_page_gen_; }

    uint64_t*       global_code_gen_ptr() noexcept { return &global_code_gen_; }
    uint64_t        global_code_gen() const noexcept { return global_code_gen_; }

    // Code-page dirty tracking for EeJit SMC / overlay invalidation
    void     mark_page_has_jit(uint32_t paddr) noexcept;
    void     clear_all_jit_marks() noexcept;
    void     invalidate_code_page(uint32_t paddr) noexcept;
    void     invalidate_code_range(uint32_t paddr, uint32_t byte_len) noexcept;
    void     invalidate_all_code() noexcept;
    uint32_t page_generation(uint32_t paddr) const noexcept {
        return code_page_gen_[(paddr & EE_RAM_MASK) >> CODE_PAGE_SHIFT];
    }

    // Fast address classification helpers
    static inline bool is_main_ram_va(uint32_t va) noexcept {
        // 0x00000000..0x01FFFFFF, 0x20000000..0x21FFFFFF, 0x30000000..0x31FFFFFF,
        // 0x80000000..0x81FFFFFF, 0xA0000000..0xA1FFFFFF
        const uint32_t top = va & 0xFE000000u;
        return top == 0x00000000u || top == 0x20000000u || top == 0x30000000u ||
               top == 0x80000000u || top == 0xA0000000u;
    }

    static inline bool is_scratchpad_va(uint32_t va) noexcept {
        return (va & 0xFFFFC000u) == EE_SCRATCHPAD_BASE;
    }

    static inline uint32_t va_to_ram_offset(uint32_t va) noexcept {
        return va & EE_RAM_MASK;
    }

    // Direct pointer helper for DMAC / ELF loader / SIF DMA
    uint8_t* dma_ptr(uint32_t addr, bool spr = false) noexcept;
    const uint8_t* dma_ptr(uint32_t addr, bool spr = false) const noexcept;

    // Typed EE bus reads
    uint8_t  read8(uint32_t va);
    uint16_t read16(uint32_t va);
    uint32_t read32(uint32_t va);
    uint64_t read64(uint32_t va);
    QWord    read128(uint32_t va);

    // Typed EE bus writes
    void write8(uint32_t va, uint8_t val);
    void write16(uint32_t va, uint16_t val);
    void write32(uint32_t va, uint32_t val);
    void write64(uint32_t va, uint64_t val);
    void write128(uint32_t va, const QWord& val);

    // Bulk RAM copy helpers (auto-invalidate JIT code pages on write)
    void write_ram_bulk(uint32_t paddr, const void* src, size_t len);
    void read_ram_bulk(uint32_t paddr, void* dst, size_t len) const;

    // Static C-ABI-friendly slowpath entry points callable directly from ARM64 JIT
    static uint8_t  jit_read8(Memory* mem, uint32_t va);
    static uint16_t jit_read16(Memory* mem, uint32_t va);
    static uint32_t jit_read32(Memory* mem, uint32_t va);
    static uint64_t jit_read64(Memory* mem, uint32_t va);
    static void     jit_read128(Memory* mem, uint32_t va, QWord* out);

    static void jit_write8(Memory* mem, uint32_t va, uint8_t val);
    static void jit_write16(Memory* mem, uint32_t va, uint16_t val);
    static void jit_write32(Memory* mem, uint32_t va, uint32_t val);
    static void jit_write64(Memory* mem, uint32_t va, uint64_t val);
    static void jit_write128(Memory* mem, uint32_t va, const QWord* val);

private:
    uint32_t read_io32(uint32_t paddr);
    uint64_t read_io64(uint32_t paddr);
    QWord    read_io128(uint32_t paddr);
    void     write_io32(uint32_t paddr, uint32_t val);
    void     write_io64(uint32_t paddr, uint64_t val);
    void     write_io128(uint32_t paddr, const QWord& val);

    inline void touch_code_page(uint32_t ram_off) noexcept {
        const uint32_t page = (ram_off & EE_RAM_MASK) >> CODE_PAGE_SHIFT;
        if (code_page_has_jit_[page]) {
            code_page_gen_[page]++;
            global_code_gen_++;
        }
    }

    Machine*  machine_         = nullptr;
    uint8_t*  ee_ram_          = nullptr;
    uint8_t*  iop_ram_         = nullptr;
    uint64_t  global_code_gen_ = 1;

    // Minor miscellaneous EE RDRAM/MCH/BIOS scratch registers
    uint32_t  mch_ricm_        = 0;
    uint32_t  mch_drd_         = 0;
    uint32_t  rdram_sdevid_    = 0;

    alignas(4096) uint8_t  scratchpad_[EE_SCRATCHPAD_SIZE] = {};
    alignas(64)   uint32_t code_page_gen_[EE_CODE_PAGES]   = {};
    alignas(64)   uint8_t  code_page_has_jit_[EE_CODE_PAGES] = {};
};

} // namespace cod3
