#include "cod3/savestate.hpp"

#include "cod3/cod3_patches.hpp"
#include "cod3/dmac_vif_gif.hpp"
#include "cod3/ee_cpu.hpp"
#include "cod3/gs.hpp"
#include "cod3/kernel_iop.hpp"
#include "cod3/memory.hpp"
#include "cod3/metal_renderer.hpp"
#include "cod3/vu.hpp"

#include <algorithm>
#include <concepts>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <fcntl.h>
#include <filesystem>
#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>

namespace cod3 {

namespace {

// Fixed 128-byte uncompressed header for instant 10-slot probing
struct SaveStateFileHeader {
    uint32_t magic;
    uint32_t version;
    uint32_t elf_crc32;
    uint32_t flags;          // bit 0: zlib compressed
    uint64_t timestamp_unix;
    uint64_t vblanks;
    uint64_t gs_frames;
    uint32_t raw_size;
    uint32_t comp_size;
    uint32_t raw_crc32;
    uint32_t reserved;
    char     level_name[64];
};
static_assert(sizeof(SaveStateFileHeader) == 120, "SaveStateFileHeader layout check");

constexpr size_t kMaxRawStateBytes  = 96u * 1024u * 1024u;
constexpr size_t kMaxCompStateBytes = 96u * 1024u * 1024u;

constexpr uint32_t kTagMeta    = make_state_tag('M', 'E', 'T', 'A');
constexpr uint32_t kTagMem     = make_state_tag('M', 'E', 'M', '0');
constexpr uint32_t kTagEe      = make_state_tag('E', 'E', '0', '0');
constexpr uint32_t kTagVu0     = make_state_tag('V', 'U', '0', '0');
constexpr uint32_t kTagVu1     = make_state_tag('V', 'U', '1', '0');
constexpr uint32_t kTagKernel  = make_state_tag('K', 'E', 'R', 'N');
constexpr uint32_t kTagIop     = make_state_tag('I', 'O', 'P', '0');
constexpr uint32_t kTagSpu2    = make_state_tag('S', 'P', 'U', '2');
constexpr uint32_t kTagIpu     = make_state_tag('I', 'P', 'U', '0');
constexpr uint32_t kTagDmac    = make_state_tag('D', 'M', 'A', 'C');
constexpr uint32_t kTagVif0    = make_state_tag('V', 'I', 'F', '0');
constexpr uint32_t kTagVif1    = make_state_tag('V', 'I', 'F', '1');
constexpr uint32_t kTagGif     = make_state_tag('G', 'I', 'F', '0');
constexpr uint32_t kTagGs      = make_state_tag('G', 'S', '0', '0');
constexpr uint32_t kTagPatches = make_state_tag('P', 'A', 'T', 'C');

// C++20 concepts so subsystems can add save_state/load_state independently without header collisions
template <typename T>
concept HasSaveLoadState = requires(T& t, const T& ct, StateWriter& w, StateReader& r) {
    { ct.save_state(w) } -> std::same_as<void>;
    { t.load_state(r) } -> std::same_as<bool>;
};

template <typename T>
concept HasInvalidateCaches = requires(T& t) {
    { t.invalidate_all_caches() } -> std::same_as<void>;
};

void write_vu_state(const VuState& vu, StateWriter& w) {
    // Pure guest registers up to offsetof(VuState, data_mem) — never serialize host pointers!
    const size_t reg_bytes = offsetof(VuState, data_mem);
    w.write_u32(static_cast<uint32_t>(reg_bytes));
    w.write_bytes(&vu, reg_bytes);
    w.write_u32(vu.data_size);
    w.write_u32(vu.micro_size);
    w.write_bytes(vu.data_storage, std::min<size_t>(vu.data_size, VU1_DATA_SIZE));
    w.write_bytes(vu.micro_storage, std::min<size_t>(vu.micro_size, VU1_CODE_SIZE));
}

bool read_vu_state(VuState& vu, bool expected_is_vu1, StateReader& r) {
    const uint32_t reg_bytes = r.read_u32();
    const size_t expected_reg_bytes = offsetof(VuState, data_mem);
    if (!r.ok() || reg_bytes != expected_reg_bytes) return false;
    std::vector<uint8_t> reg_buf(expected_reg_bytes);
    if (!r.read_bytes(reg_buf.data(), expected_reg_bytes)) return false;

    const uint32_t expected_dsz = expected_is_vu1 ? VU1_DATA_SIZE : VU0_DATA_SIZE;
    const uint32_t expected_msz = expected_is_vu1 ? VU1_CODE_SIZE : VU0_CODE_SIZE;
    const uint32_t dsz = r.read_u32();
    const uint32_t msz = r.read_u32();
    if (!r.ok() || dsz != expected_dsz || msz != expected_msz ||
        r.remaining() < static_cast<size_t>(dsz) + static_cast<size_t>(msz)) {
        return false;
    }

    std::memcpy(&vu, reg_buf.data(), expected_reg_bytes);
    if (!r.read_bytes(vu.data_storage, dsz)) return false;
    if (!r.read_bytes(vu.micro_storage, msz)) return false;

    // Enforce immutable hardware geometry, alignment, and host pointers
    vu.is_vu1        = expected_is_vu1 ? 1u : 0u;
    vu.data_mem      = vu.data_storage;
    vu.micro_mem     = vu.micro_storage;
    vu.data_size     = expected_dsz;
    vu.data_mask     = expected_dsz - 1u;
    vu.micro_size    = expected_msz;
    vu.micro_mask    = expected_msz - 1u;
    vu.pc           &= (vu.micro_mask & ~7u);
    vu.branch_target &= (vu.micro_mask & ~7u);
    vu.xgkick_addr  &= 0x3FFu;
    std::memset(vu.fmac_pipe_dst, 0, sizeof(vu.fmac_pipe_dst));
    std::memset(vu.fmac_pipe_mask, 0, sizeof(vu.fmac_pipe_mask));
    vu.micro_gen++;
    vu.vf[0].x       = 0.0f;
    vu.vf[0].y       = 0.0f;
    vu.vf[0].z       = 0.0f;
    vu.vf[0].w       = 1.0f;
    vu.vi[0]         = 0u;
    std::memset(vu.fmac_pipe_dst, 0, sizeof(vu.fmac_pipe_dst));
    std::memset(vu.fmac_pipe_mask, 0, sizeof(vu.fmac_pipe_mask));
    return true;
}

bool write_all_fd(int fd, const void* buf, size_t len) noexcept {
    const auto* p = static_cast<const uint8_t*>(buf);
    size_t rem = len;
    while (rem > 0u) {
        const ssize_t n = write(fd, p, rem);
        if (n <= 0) return false;
        p += n;
        rem -= static_cast<size_t>(n);
    }
    return true;
}

bool read_all_fd(int fd, void* buf, size_t len) noexcept {
    auto* p = static_cast<uint8_t*>(buf);
    size_t rem = len;
    while (rem > 0u) {
        const ssize_t n = read(fd, p, rem);
        if (n <= 0) return false;
        p += n;
        rem -= static_cast<size_t>(n);
    }
    return true;
}

} // namespace

std::string SaveStateManager::slot_path(int slot) const {
    if (dir_.empty() || slot < 1 || slot > kNumSaveSlots) return {};
    char fname[32];
    std::snprintf(fname, sizeof(fname), "slot_%02d.sstate", slot);
    return (std::filesystem::path(dir_) / fname).string();
}

SaveSlotInfo SaveStateManager::probe_slot(int slot) const {
    SaveSlotInfo info{};
    info.slot = slot;
    info.path = slot_path(slot);
    if (info.path.empty()) return info;

    const int fd = open(info.path.c_str(), O_RDONLY | O_NOFOLLOW);
    if (fd < 0) return info;

    struct stat st{};
    SaveStateFileHeader hdr{};
    const bool ok = (fstat(fd, &st) == 0) &&
                    S_ISREG(st.st_mode) &&
                    static_cast<size_t>(st.st_size) >= sizeof(SaveStateFileHeader) &&
                    read_all_fd(fd, &hdr, sizeof(hdr));
    close(fd);
    if (!ok) return info;

    if (hdr.magic != kSaveStateMagic || hdr.version != kSaveStateVersion) return info;
    if (hdr.raw_size == 0u || hdr.raw_size > kMaxRawStateBytes ||
        hdr.comp_size == 0u || hdr.comp_size > kMaxCompStateBytes) {
        return info;
    }

    info.occupied       = true;
    info.elf_crc32      = hdr.elf_crc32;
    info.timestamp_unix = hdr.timestamp_unix;
    info.vblanks        = hdr.vblanks;
    info.gs_frames      = hdr.gs_frames;
    info.file_bytes     = static_cast<uint64_t>(st.st_size);
    hdr.level_name[sizeof(hdr.level_name) - 1] = '\0';
    info.level_name     = hdr.level_name;
    return info;
}

std::array<SaveSlotInfo, kNumSaveSlots> SaveStateManager::list_slots() const {
    std::array<SaveSlotInfo, kNumSaveSlots> out{};
    for (int i = 0; i < kNumSaveSlots; ++i) {
        out[static_cast<size_t>(i)] = probe_slot(i + 1);
    }
    return out;
}

bool SaveStateManager::serialize_machine(Machine& m, uint64_t vblanks, uint64_t gs_frames,
                                         StateWriter& out, std::string& err_out) {
    if (!m.mem || !m.ee_state || !m.vu0_state || !m.vu1_state) {
        err_out = "Machine core subsystems unavailable";
        return false;
    }

    out.write_section(kTagMeta, [&](StateWriter& w) {
        w.write_u32(kSaveStateVersion);
        w.write_u64(vblanks);
        w.write_u64(gs_frames);
    });

    out.write_section(kTagMem, [&](StateWriter& w) {
        w.write_u32(static_cast<uint32_t>(EE_RAM_SIZE));
        w.write_u32(static_cast<uint32_t>(EE_SCRATCHPAD_SIZE));
        w.write_u32(static_cast<uint32_t>(IOP_RAM_SIZE));
        w.write_bytes(m.mem->ram(), EE_RAM_SIZE);
        w.write_bytes(m.mem->scratchpad(), EE_SCRATCHPAD_SIZE);
        w.write_bytes(m.mem->iop_ram(), IOP_RAM_SIZE);
    });

    out.write_section(kTagEe, [&](StateWriter& w) {
        // Pure guest CPU state up to offsetof(EeState, ram_ptr)
        const size_t guest_bytes = offsetof(EeState, ram_ptr);
        w.write_u32(static_cast<uint32_t>(guest_bytes));
        w.write_bytes(m.ee_state, guest_bytes);
    });

    out.write_section(kTagVu0, [&](StateWriter& w) { write_vu_state(*m.vu0_state, w); });
    out.write_section(kTagVu1, [&](StateWriter& w) { write_vu_state(*m.vu1_state, w); });

    auto save_opt = [&]<typename T>(uint32_t tag, T* ptr) {
        if constexpr (HasSaveLoadState<T>) {
            if (ptr) {
                out.write_section(tag, [&](StateWriter& w) { ptr->save_state(w); });
            }
        } else {
            (void)tag;
            (void)ptr;
        }
    };

    save_opt(kTagKernel, m.kernel);
    save_opt(kTagIop, m.iop);
    save_opt(kTagSpu2, m.spu2);
    save_opt(kTagIpu, m.ipu);
    save_opt(kTagDmac, m.dmac);
    save_opt(kTagVif0, m.vif0);
    save_opt(kTagVif1, m.vif1);
    save_opt(kTagGif, m.gif);
    save_opt(kTagGs, m.gs);
    save_opt(kTagPatches, m.patches);
    return true;
}

namespace {

bool deserialize_machine_apply(Machine& m, const uint8_t* data, size_t len,
                               uint64_t& out_vblanks, uint64_t& out_gs_frames,
                               std::string& err_out) {
    StateReader r(data, len);
    bool got_meta = false;
    bool got_mem  = false;
    bool got_ee   = false;
    bool got_vu0  = false;
    bool got_vu1  = false;

    while (r.remaining() > 0u) {
        uint32_t tag = 0u, slen = 0u;
        if (!r.read_section_header(tag, slen)) {
            err_out = "Truncated save state section header";
            return false;
        }
        StateReader sr = r.sub_reader(slen);
        if (!sr.ok()) {
            err_out = "Truncated save state section payload";
            return false;
        }

        auto load_opt = [&]<typename T>(T* ptr) -> bool {
            if constexpr (HasSaveLoadState<T>) {
                if (ptr) return ptr->load_state(sr);
            }
            return true;
        };

        switch (tag) {
            case kTagMeta: {
                const uint32_t ver = sr.read_u32();
                if (!sr.ok() || ver != kSaveStateVersion) {
                    err_out = "Unsupported save state version";
                    return false;
                }
                out_vblanks   = sr.read_u64();
                out_gs_frames = sr.read_u64();
                got_meta = sr.ok();
                break;
            }
            case kTagMem: {
                const uint32_t ee_sz  = sr.read_u32();
                const uint32_t spr_sz = sr.read_u32();
                const uint32_t iop_sz = sr.read_u32();
                if (!sr.ok() || ee_sz != EE_RAM_SIZE || spr_sz != EE_SCRATCHPAD_SIZE || iop_sz != IOP_RAM_SIZE) {
                    err_out = "Memory geometry mismatch in save state";
                    return false;
                }
                if (!sr.read_bytes(m.mem->ram(), EE_RAM_SIZE) ||
                    !sr.read_bytes(m.mem->scratchpad(), EE_SCRATCHPAD_SIZE) ||
                    !sr.read_bytes(m.mem->iop_ram(), IOP_RAM_SIZE)) {
                    err_out = "Truncated memory section";
                    return false;
                }
                m.mem->invalidate_all_code();
                got_mem = true;
                break;
            }
            case kTagEe: {
                const uint32_t guest_bytes = sr.read_u32();
                const size_t expected = offsetof(EeState, ram_ptr);
                if (!sr.ok() || guest_bytes != expected || !sr.read_bytes(m.ee_state, expected)) {
                    err_out = "EE CPU state mismatch";
                    return false;
                }
                m.ee_state->gpr[0] = QWord{};
                // Re-anchor host pointers defensively
                m.ee_state->ram_ptr             = m.mem->ram();
                m.ee_state->spr_ptr             = m.mem->scratchpad();
                m.ee_state->code_page_gen_ptr   = m.mem->code_page_gen();
                m.ee_state->global_code_gen_ptr = m.mem->global_code_gen_ptr();
                m.ee_state->vu0_ptr             = m.vu0_state;
                m.ee_state->mem_ptr             = m.mem;
                m.ee_state->machine_ptr         = &m;
                m.ee_state->count_scale_base    = 0ULL;
                m.ee_state->count_scale_shift   = 0u;
                __atomic_store_n(&m.ee_state->async_exit_requested, 0u, __ATOMIC_RELEASE);
                got_ee = true;
                break;
            }
            case kTagVu0:
                if (!read_vu_state(*m.vu0_state, false, sr)) { err_out = "VU0 state mismatch"; return false; }
                got_vu0 = true;
                break;
            case kTagVu1:
                if (!read_vu_state(*m.vu1_state, true, sr)) { err_out = "VU1 state mismatch"; return false; }
                got_vu1 = true;
                break;
            case kTagKernel:
                if (!load_opt(m.kernel)) { err_out = "Kernel state restore failed"; return false; }
                break;
            case kTagIop:
                if (!load_opt(m.iop)) { err_out = "IOP/SIF state restore failed"; return false; }
                break;
            case kTagSpu2:
                if (!load_opt(m.spu2)) { err_out = "SPU2 state restore failed"; return false; }
                break;
            case kTagIpu:
                if (!load_opt(m.ipu)) { err_out = "IPU state restore failed"; return false; }
                break;
            case kTagDmac:
                if (!load_opt(m.dmac)) { err_out = "DMAC state restore failed"; return false; }
                break;
            case kTagVif0:
                if (!load_opt(m.vif0)) { err_out = "VIF0 state restore failed"; return false; }
                break;
            case kTagVif1:
                if (!load_opt(m.vif1)) { err_out = "VIF1 state restore failed"; return false; }
                break;
            case kTagGif:
                if (!load_opt(m.gif)) { err_out = "GIF state restore failed"; return false; }
                break;
            case kTagGs:
                if (!load_opt(m.gs)) { err_out = "GS state restore failed"; return false; }
                break;
            case kTagPatches:
                if (!load_opt(m.patches)) { err_out = "Patches state restore failed"; return false; }
                break;
            default:
                // Forward-compatible: ignore unknown optional sections
                break;
        }
    }

    if (!got_meta || !got_mem || !got_ee || !got_vu0 || !got_vu1) {
        err_out = "Incomplete save state (missing core sections)";
        return false;
    }

    // Flush JIT code caches & GPU texture/RT caches cleanly after restoring RAM/VRAM
    if (m.ee_jit) m.ee_jit->invalidate_all();
    if (m.vu_jit) m.vu_jit->invalidate_all();
    if constexpr (HasInvalidateCaches<MetalRenderer>) {
        if (m.renderer) m.renderer->invalidate_all_caches();
    }
    return true;
}

} // namespace

bool SaveStateManager::deserialize_machine(Machine& m, const uint8_t* data, size_t len,
                                           uint64_t& out_vblanks, uint64_t& out_gs_frames,
                                           std::string& err_out) {
    if (!m.mem || !m.ee_state || !m.vu0_state || !m.vu1_state) {
        err_out = "Machine core subsystems unavailable";
        return false;
    }

    // Pass 1: Read-only structural & core-geometry pre-validation before mutating anything.
    {
        StateReader pre(data, len);
        bool has_meta = false, has_mem = false, has_ee = false, has_vu0 = false, has_vu1 = false;
        while (pre.remaining() > 0u) {
            uint32_t tag = 0u, slen = 0u;
            if (!pre.read_section_header(tag, slen)) {
                err_out = "Truncated save state section header";
                return false;
            }
            StateReader sr = pre.sub_reader(slen);
            if (!sr.ok()) {
                err_out = "Truncated save state section payload";
                return false;
            }
            if (tag == kTagMeta) {
                const uint32_t ver = sr.read_u32();
                (void)sr.read_u64();
                (void)sr.read_u64();
                if (!sr.ok() || ver != kSaveStateVersion) {
                    err_out = "Unsupported save state version";
                    return false;
                }
                has_meta = true;
            } else if (tag == kTagMem) {
                const uint32_t ee_sz  = sr.read_u32();
                const uint32_t spr_sz = sr.read_u32();
                const uint32_t iop_sz = sr.read_u32();
                if (!sr.ok() || ee_sz != EE_RAM_SIZE || spr_sz != EE_SCRATCHPAD_SIZE || iop_sz != IOP_RAM_SIZE ||
                    sr.remaining() < (EE_RAM_SIZE + EE_SCRATCHPAD_SIZE + IOP_RAM_SIZE)) {
                    err_out = "Memory geometry mismatch in save state";
                    return false;
                }
                has_mem = true;
            } else if (tag == kTagEe) {
                const uint32_t guest_bytes = sr.read_u32();
                const size_t expected = offsetof(EeState, ram_ptr);
                if (!sr.ok() || guest_bytes != expected || sr.remaining() < expected) {
                    err_out = "EE CPU state mismatch";
                    return false;
                }
                has_ee = true;
            } else if (tag == kTagVu0) {
                has_vu0 = true;
            } else if (tag == kTagVu1) {
                has_vu1 = true;
            }
        }
        if (!has_meta || !has_mem || !has_ee || !has_vu0 || !has_vu1) {
            err_out = "Incomplete save state (missing core sections)";
            return false;
        }
    }

    // Pass 2: Capture an in-memory rollback snapshot so a mid-load subsystem failure
    // (e.g., corrupted SPU2/GS section) never leaves a partially restored machine.
    StateWriter rollback_writer;
    std::string rb_err;
    const bool have_rollback = serialize_machine(m, out_vblanks, out_gs_frames, rollback_writer, rb_err);
    const uint64_t saved_vb = out_vblanks;
    const uint64_t saved_gs = out_gs_frames;

    if (deserialize_machine_apply(m, data, len, out_vblanks, out_gs_frames, err_out)) {
        return true;
    }

    if (have_rollback) {
        uint64_t rb_vb = saved_vb;
        uint64_t rb_gs = saved_gs;
        std::string rb_restore_err;
        (void)deserialize_machine_apply(m, rollback_writer.buffer().data(), rollback_writer.buffer().size(),
                                        rb_vb, rb_gs, rb_restore_err);
    }
    out_vblanks   = saved_vb;
    out_gs_frames = saved_gs;
    return false;
}

bool SaveStateManager::save_slot(int slot, Machine& m, uint32_t elf_crc32,
                                 uint64_t vblanks, uint64_t gs_frames,
                                 const std::string& level_name, std::string& err_out) const {
    const std::string dst_path = slot_path(slot);
    if (dst_path.empty()) {
        err_out = "Invalid save slot or state directory";
        return false;
    }
    std::error_code ec;
    std::filesystem::create_directories(dir_, ec);
    struct stat st{};
    if (lstat(dst_path.c_str(), &st) == 0 && S_ISLNK(st.st_mode)) {
        err_out = "Refusing to overwrite symlinked save state";
        return false;
    }

    StateWriter sw(40u * 1024u * 1024u);
    if (!serialize_machine(m, vblanks, gs_frames, sw, err_out)) {
        return false;
    }
    const auto& raw = sw.buffer();
    if (raw.empty() || raw.size() > kMaxRawStateBytes) {
        err_out = "Serialized save state exceeds bounds";
        return false;
    }

    const uLong raw_crc = crc32(0L, raw.data(), static_cast<uInt>(raw.size()));
    uLongf comp_bound = compressBound(static_cast<uLong>(raw.size()));
    std::vector<uint8_t> comp(static_cast<size_t>(comp_bound));
    if (compress2(comp.data(), &comp_bound, raw.data(), static_cast<uLong>(raw.size()), Z_BEST_SPEED) != Z_OK) {
        err_out = "zlib compression failed";
        return false;
    }
    comp.resize(static_cast<size_t>(comp_bound));

    SaveStateFileHeader hdr{};
    hdr.magic          = kSaveStateMagic;
    hdr.version        = kSaveStateVersion;
    hdr.elf_crc32      = elf_crc32;
    hdr.flags          = 1u; // zlib compressed
    hdr.timestamp_unix = static_cast<uint64_t>(std::time(nullptr));
    hdr.vblanks        = vblanks;
    hdr.gs_frames      = gs_frames;
    hdr.raw_size       = static_cast<uint32_t>(raw.size());
    hdr.comp_size      = static_cast<uint32_t>(comp.size());
    hdr.raw_crc32      = static_cast<uint32_t>(raw_crc);
    std::snprintf(hdr.level_name, sizeof(hdr.level_name), "%s",
                  level_name.empty() ? "unknown" : level_name.c_str());

    const std::string tmp_path = dst_path + ".tmp." + std::to_string(static_cast<unsigned long>(getpid()));
    unlink(tmp_path.c_str());
    const int fd = open(tmp_path.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
    if (fd < 0) {
        err_out = "Failed to open temporary save state file";
        return false;
    }
    const bool ok = write_all_fd(fd, &hdr, sizeof(hdr)) &&
                    write_all_fd(fd, comp.data(), comp.size()) &&
                    (fsync(fd) == 0);
    close(fd);
    if (!ok) {
        unlink(tmp_path.c_str());
        err_out = "Failed to write save state to disk";
        return false;
    }
    if (rename(tmp_path.c_str(), dst_path.c_str()) != 0) {
        unlink(tmp_path.c_str());
        err_out = "Failed to finalize save state file";
        return false;
    }
    return true;
}

bool SaveStateManager::load_slot(int slot, Machine& m, uint32_t expected_elf_crc32,
                                 uint64_t& out_vblanks, uint64_t& out_gs_frames,
                                 std::string& err_out) const {
    const std::string src_path = slot_path(slot);
    if (src_path.empty()) {
        err_out = "Invalid save slot";
        return false;
    }
    const int fd = open(src_path.c_str(), O_RDONLY | O_NOFOLLOW);
    if (fd < 0) {
        err_out = "Save slot is empty";
        return false;
    }
    struct stat st{};
    SaveStateFileHeader hdr{};
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) ||
        static_cast<size_t>(st.st_size) < sizeof(hdr) ||
        !read_all_fd(fd, &hdr, sizeof(hdr))) {
        close(fd);
        err_out = "Failed to read save state header";
        return false;
    }
    if (hdr.magic != kSaveStateMagic || hdr.version != kSaveStateVersion) {
        close(fd);
        err_out = "Invalid or incompatible save state file";
        return false;
    }
    if (expected_elf_crc32 != 0u && hdr.elf_crc32 != 0u && hdr.elf_crc32 != expected_elf_crc32) {
        close(fd);
        err_out = "Save state belongs to a different game revision";
        return false;
    }
    if (hdr.raw_size == 0u || hdr.raw_size > kMaxRawStateBytes ||
        hdr.comp_size == 0u || hdr.comp_size > kMaxCompStateBytes ||
        static_cast<size_t>(st.st_size) < sizeof(hdr) + hdr.comp_size) {
        close(fd);
        err_out = "Corrupted save state payload size";
        return false;
    }

    std::vector<uint8_t> comp(hdr.comp_size);
    const bool read_ok = read_all_fd(fd, comp.data(), comp.size());
    close(fd);
    if (!read_ok) {
        err_out = "Failed to read compressed save state payload";
        return false;
    }

    std::vector<uint8_t> raw(hdr.raw_size);
    uLongf dest_len = static_cast<uLongf>(hdr.raw_size);
    if (uncompress(raw.data(), &dest_len, comp.data(), static_cast<uLong>(comp.size())) != Z_OK ||
        dest_len != hdr.raw_size) {
        err_out = "Failed to decompress save state";
        return false;
    }
    const uLong actual_crc = crc32(0L, raw.data(), static_cast<uInt>(raw.size()));
    if (static_cast<uint32_t>(actual_crc) != hdr.raw_crc32) {
        err_out = "Save state integrity check (CRC32) failed";
        return false;
    }

    return deserialize_machine(m, raw.data(), raw.size(), out_vblanks, out_gs_frames, err_out);
}

bool SaveStateManager::clear_slot(int slot, std::string& err_out) const {
    const std::string p = slot_path(slot);
    if (p.empty()) {
        err_out = "Invalid save slot";
        return false;
    }
    struct stat st{};
    if (lstat(p.c_str(), &st) != 0) {
        return true; // Already empty
    }
    if (S_ISLNK(st.st_mode)) {
        err_out = "Refusing to delete symlink";
        return false;
    }
    if (unlink(p.c_str()) != 0) {
        err_out = "Failed to clear save slot";
        return false;
    }
    return true;
}

} // namespace cod3
