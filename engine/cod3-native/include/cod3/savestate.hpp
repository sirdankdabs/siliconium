#pragma once

#include "cod3/types.hpp"

#include <array>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <string>
#include <type_traits>
#include <vector>

namespace cod3 {

// ============================================================================
// Deterministic Compressed Save State Subsystem (10 Slots: slot_01..slot_10)
//   - Binary format: 120-byte uncompressed header (magic "SC3S", v1, ELF CRC32,
//     timestamp, vblanks, gs_frames, level_name, raw/compressed sizes + CRC32)
//     followed by zlib-compressed section-framed machine snapshot.
//   - Zero external dependencies (macOS system /usr/lib/libz.1.dylib only).
//   - Atomic temp+rename writes and O_NOFOLLOW symlink-safe I/O.
// ============================================================================

inline constexpr int      kNumSaveSlots     = 10;
inline constexpr uint32_t kSaveStateMagic   = 0x53334353u; // "SC3S"
inline constexpr uint32_t kSaveStateVersion = 1u;

constexpr uint32_t make_state_tag(char a, char b, char c, char d) noexcept {
    return static_cast<uint32_t>(static_cast<uint8_t>(a)) |
           (static_cast<uint32_t>(static_cast<uint8_t>(b)) << 8) |
           (static_cast<uint32_t>(static_cast<uint8_t>(c)) << 16) |
           (static_cast<uint32_t>(static_cast<uint8_t>(d)) << 24);
}

class StateWriter {
public:
    StateWriter() { buf_.reserve(64u * 1024u); }
    explicit StateWriter(size_t reserve_bytes) { buf_.reserve(reserve_bytes); }

    void write_u8(uint8_t v) { buf_.push_back(v); }
    void write_bool(bool v) { write_u8(v ? 1u : 0u); }

    void write_u16(uint16_t v) {
        uint8_t b[2] = {static_cast<uint8_t>(v & 0xFFu), static_cast<uint8_t>((v >> 8) & 0xFFu)};
        write_bytes(b, sizeof(b));
    }

    void write_u32(uint32_t v) {
        uint8_t b[4] = {
            static_cast<uint8_t>(v & 0xFFu),
            static_cast<uint8_t>((v >> 8) & 0xFFu),
            static_cast<uint8_t>((v >> 16) & 0xFFu),
            static_cast<uint8_t>((v >> 24) & 0xFFu),
        };
        write_bytes(b, sizeof(b));
    }

    void write_u64(uint64_t v) {
        write_u32(static_cast<uint32_t>(v & 0xFFFFFFFFu));
        write_u32(static_cast<uint32_t>(v >> 32));
    }

    void write_i32(int32_t v) { write_u32(static_cast<uint32_t>(v)); }
    void write_i64(int64_t v) { write_u64(static_cast<uint64_t>(v)); }
    void write_f32(float v) { write_u32(f32_to_u32(v)); }
    void write_f64(double v) {
        uint64_t bits = 0;
        std::memcpy(&bits, &v, sizeof(bits));
        write_u64(bits);
    }

    void write_bytes(const void* data, size_t len) {
        if (len == 0u || !data) return;
        const auto* p = static_cast<const uint8_t*>(data);
        buf_.insert(buf_.end(), p, p + len);
    }

    void write_string(const std::string& s) {
        const uint32_t len = static_cast<uint32_t>(std::min<size_t>(s.size(), 65535u));
        write_u32(len);
        if (len > 0u) write_bytes(s.data(), len);
    }

    template <typename T>
    void write_pod(const T& v) {
        static_assert(std::is_trivially_copyable_v<T>, "write_pod requires trivially copyable type");
        write_bytes(&v, sizeof(T));
    }

    template <typename Fn>
    void write_section(uint32_t tag, Fn&& fn) {
        write_u32(tag);
        const size_t len_off = buf_.size();
        write_u32(0u);
        const size_t start = buf_.size();
        fn(*this);
        const uint32_t payload_len = static_cast<uint32_t>(buf_.size() - start);
        buf_[len_off + 0] = static_cast<uint8_t>(payload_len & 0xFFu);
        buf_[len_off + 1] = static_cast<uint8_t>((payload_len >> 8) & 0xFFu);
        buf_[len_off + 2] = static_cast<uint8_t>((payload_len >> 16) & 0xFFu);
        buf_[len_off + 3] = static_cast<uint8_t>((payload_len >> 24) & 0xFFu);
    }

    const std::vector<uint8_t>& buffer() const noexcept { return buf_; }
    size_t size() const noexcept { return buf_.size(); }

private:
    std::vector<uint8_t> buf_;
};

class StateReader {
public:
    StateReader(const uint8_t* data, size_t len) noexcept
        : data_(data), len_(len), pos_(0u), ok_(data != nullptr || len == 0u) {}

    bool   ok() const noexcept { return ok_; }
    size_t pos() const noexcept { return pos_; }
    size_t size() const noexcept { return len_; }
    size_t remaining() const noexcept { return (pos_ <= len_) ? (len_ - pos_) : 0u; }
    void   fail() noexcept { ok_ = false; }

    bool read_bytes(void* dst, size_t n) noexcept {
        if (!ok_ || n > remaining()) {
            ok_ = false;
            return false;
        }
        if (n > 0u && dst) {
            std::memcpy(dst, data_ + pos_, n);
        }
        pos_ += n;
        return true;
    }

    bool skip(size_t n) noexcept {
        if (!ok_ || n > remaining()) {
            ok_ = false;
            return false;
        }
        pos_ += n;
        return true;
    }

    uint8_t read_u8() noexcept {
        uint8_t v = 0u;
        read_bytes(&v, 1u);
        return v;
    }

    bool read_bool() noexcept { return read_u8() != 0u; }

    uint16_t read_u16() noexcept {
        uint8_t b[2] = {};
        if (!read_bytes(b, 2u)) return 0u;
        return static_cast<uint16_t>(b[0]) | (static_cast<uint16_t>(b[1]) << 8);
    }

    uint32_t read_u32() noexcept {
        uint8_t b[4] = {};
        if (!read_bytes(b, 4u)) return 0u;
        return static_cast<uint32_t>(b[0]) |
               (static_cast<uint32_t>(b[1]) << 8) |
               (static_cast<uint32_t>(b[2]) << 16) |
               (static_cast<uint32_t>(b[3]) << 24);
    }

    uint64_t read_u64() noexcept {
        const uint64_t lo = read_u32();
        const uint64_t hi = read_u32();
        return lo | (hi << 32);
    }

    int32_t read_i32() noexcept { return static_cast<int32_t>(read_u32()); }
    int64_t read_i64() noexcept { return static_cast<int64_t>(read_u64()); }
    float   read_f32() noexcept { return u32_to_f32(read_u32()); }
    double  read_f64() noexcept {
        const uint64_t bits = read_u64();
        double v = 0.0;
        std::memcpy(&v, &bits, sizeof(v));
        return v;
    }

    bool read_string(std::string& out, size_t max_len = 4096u) {
        const uint32_t len = read_u32();
        if (!ok_ || len > max_len || len > remaining()) {
            ok_ = false;
            return false;
        }
        out.assign(reinterpret_cast<const char*>(data_ + pos_), len);
        pos_ += len;
        return true;
    }

    template <typename T>
    bool read_pod(T& v) noexcept {
        static_assert(std::is_trivially_copyable_v<T>, "read_pod requires trivially copyable type");
        return read_bytes(&v, sizeof(T));
    }

    bool read_section_header(uint32_t& out_tag, uint32_t& out_len) noexcept {
        out_tag = read_u32();
        out_len = read_u32();
        if (!ok_ || out_len > remaining()) {
            ok_ = false;
            return false;
        }
        return true;
    }

    StateReader sub_reader(uint32_t len) noexcept {
        if (!ok_ || len > remaining()) {
            ok_ = false;
            return StateReader(nullptr, 0u);
        }
        StateReader sub(data_ + pos_, len);
        pos_ += len;
        return sub;
    }

private:
    const uint8_t* data_ = nullptr;
    size_t         len_  = 0u;
    size_t         pos_  = 0u;
    bool           ok_   = false;
};

struct SaveSlotInfo {
    int         slot           = 0; // 1..kNumSaveSlots
    bool        occupied       = false;
    uint32_t    elf_crc32      = 0;
    uint64_t    timestamp_unix = 0;
    uint64_t    vblanks        = 0;
    uint64_t    gs_frames      = 0;
    uint64_t    file_bytes     = 0;
    std::string level_name;
    std::string path;
};

class SaveStateManager {
public:
    SaveStateManager() = default;
    explicit SaveStateManager(std::string dir) : dir_(std::move(dir)) {}

    void set_directory(const std::string& dir) { dir_ = dir; }
    const std::string& directory() const noexcept { return dir_; }

    std::string slot_path(int slot) const;
    SaveSlotInfo probe_slot(int slot) const;
    std::array<SaveSlotInfo, kNumSaveSlots> list_slots() const;

    bool save_slot(int slot, Machine& m, uint32_t elf_crc32,
                   uint64_t vblanks, uint64_t gs_frames,
                   const std::string& level_name, std::string& err_out) const;

    bool load_slot(int slot, Machine& m, uint32_t expected_elf_crc32,
                   uint64_t& out_vblanks, uint64_t& out_gs_frames,
                   std::string& err_out) const;

    bool clear_slot(int slot, std::string& err_out) const;

    // Low-level snapshot helpers (also used by unit tests)
    static bool serialize_machine(Machine& m, uint64_t vblanks, uint64_t gs_frames,
                                  StateWriter& out, std::string& err_out);
    static bool deserialize_machine(Machine& m, const uint8_t* data, size_t len,
                                    uint64_t& out_vblanks, uint64_t& out_gs_frames,
                                    std::string& err_out);

private:
    std::string dir_;
};

} // namespace cod3
