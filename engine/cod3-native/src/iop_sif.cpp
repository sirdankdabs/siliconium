#include "cod3/kernel_iop.hpp"
#include "cod3/dmac_vif_gif.hpp"
#include "cod3/memory.hpp"
#include "cod3/platform.hpp"
#include "cod3/savestate.hpp"

#include <algorithm>
#include <array>
#include <cctype>
#include <cerrno>
#include <cstring>
#include <ctime>
#include <deque>
#include <fcntl.h>
#include <filesystem>
#include <fstream>
#include <limits>
#include <unordered_map>
#include <unordered_set>
#include <unistd.h>
#include <vector>

namespace cod3 {

namespace {

inline uint16_t rd16_le(const uint8_t* p) noexcept {
    uint16_t v;
    std::memcpy(&v, p, 2);
    return v;
}

inline uint32_t rd32_le(const uint8_t* p) noexcept {
    uint32_t v;
    std::memcpy(&v, p, 4);
    return v;
}

inline void wr16_le(uint8_t* p, uint16_t v) noexcept {
    std::memcpy(p, &v, 2);
}

inline void wr32_le(uint8_t* p, uint32_t v) noexcept {
    std::memcpy(p, &v, 4);
}

inline uint8_t to_bcd(int v) noexcept {
    v = std::clamp(v, 0, 99);
    return static_cast<uint8_t>(((v / 10) << 4) | (v % 10));
}

// Normalize PS2 ISO9660 path to uppercase without device prefix, leading slash, or ;1 suffix
std::string normalize_iso_path(const std::string& raw) {
    std::string s = raw;
    // Strip optional device prefix (cdrom0:, cdrom:, host0:, host:)
    const size_t colon = s.find(':');
    if (colon != std::string::npos) {
        s = s.substr(colon + 1);
    }
    for (char& c : s) {
        if (c == '\\') c = '/';
        else c = static_cast<char>(std::toupper(static_cast<unsigned char>(c)));
    }
    while (!s.empty() && s.front() == '/') s.erase(s.begin());
    const size_t semi = s.find(';');
    if (semi != std::string::npos) s.resize(semi);
    while (!s.empty() && s.back() == '/') s.pop_back();
    return s;
}

// Simple wildcard match for PS2 Memory Card sceMcGetDir patterns (* and ?)
bool wildcard_match(const char* pat, const char* str) noexcept {
    if (!pat || !*pat) return true;
    while (*pat) {
        if (*pat == '*') {
            while (*pat == '*') ++pat;
            if (!*pat) return true;
            while (*str) {
                if (wildcard_match(pat, str)) return true;
                ++str;
            }
            return false;
        }
        if (!*str) return false;
        if (*pat != '?' &&
            std::tolower(static_cast<unsigned char>(*pat)) != std::tolower(static_cast<unsigned char>(*str))) {
            return false;
        }
        ++pat;
        ++str;
    }
    return *str == '\0';
}

// Sanitize & strictly contain a PS2 Memory Card / host0 relative path inside root_dir.
// Rejects any symlink component (intermediate or leaf), verifies strict component prefix against
// weakly_canonical(root_dir), and optionally forbids resolving to root_dir itself (for open/mkdir/delete).
bool resolve_contained_path(const std::filesystem::path& root_dir,
                            const std::string& cwd,
                            const std::string& raw_path,
                            std::filesystem::path& out_path,
                            bool allow_root = false) {
    out_path.clear();
    if (root_dir.empty()) return false;
    if (raw_path.find('\0') != std::string::npos || cwd.find('\0') != std::string::npos) return false;

    std::error_code ec;
    const auto canon_root = std::filesystem::weakly_canonical(root_dir, ec);
    if (ec || canon_root.empty()) return false;

    std::string p = raw_path;
    const size_t colon = p.find(':');
    if (colon != std::string::npos) p = p.substr(colon + 1);
    for (char& c : p) {
        if (c == '\\') c = '/';
    }

    std::string combined;
    if (!p.empty() && p.front() == '/') {
        combined = p;
    } else if (!cwd.empty() && cwd != "/") {
        combined = cwd + "/" + p;
    } else {
        combined = p;
    }

    std::vector<std::string> parts;
    size_t i = 0;
    while (i < combined.size()) {
        while (i < combined.size() && combined[i] == '/') ++i;
        size_t j = i;
        while (j < combined.size() && combined[j] != '/') ++j;
        if (j > i) {
            std::string seg = combined.substr(i, j - i);
            if (seg == "..") {
                if (!parts.empty()) parts.pop_back();
            } else if (seg != ".") {
                parts.push_back(std::move(seg));
            }
        }
        i = j;
    }

    if (parts.empty() && !allow_root) {
        return false;
    }

    // Walk component-by-component from canon_root and reject ANY symlink along the path
    std::filesystem::path cur = canon_root;
    for (const auto& seg : parts) {
        cur /= seg;
        const auto st = std::filesystem::symlink_status(cur, ec);
        if (!ec && std::filesystem::is_symlink(st)) {
            return false;
        }
        ec.clear();
    }

    const auto canon_out = std::filesystem::weakly_canonical(cur, ec);
    if (ec || canon_out.empty()) return false;

    // Enforce strict component prefix: every component of canon_root must match canon_out
    auto ri = canon_root.begin();
    auto oi = canon_out.begin();
    while (ri != canon_root.end()) {
        if (oi == canon_out.end() || *ri != *oi) {
            return false;
        }
        ++ri;
        ++oi;
    }
    const bool is_root = (oi == canon_out.end());
    if (is_root && !allow_root) {
        return false;
    }

    out_path = canon_out;
    return true;
}

// PS2 SIF status / command constants
constexpr uint32_t SIF_STAT_SIFINIT = 0x00010000u;
constexpr uint32_t SIF_STAT_CMDINIT = 0x00020000u;
constexpr uint32_t SIF_STAT_BOOTEND = 0x00040000u;
constexpr uint32_t SIF_STAT_READY   = SIF_STAT_SIFINIT | SIF_STAT_CMDINIT | SIF_STAT_BOOTEND;

constexpr uint32_t SIF_CMD_CHANGE_SADDR = 0x80000000u;
constexpr uint32_t SIF_CMD_SET_SREG     = 0x80000001u;
constexpr uint32_t SIF_CMD_INIT_CMD     = 0x80000002u;
constexpr uint32_t SIF_CMD_RESET_CMD    = 0x80000003u;
constexpr uint32_t SIF_CMD_RPC_END      = 0x80000008u;
constexpr uint32_t SIF_CMD_RPC_BIND     = 0x80000009u;
constexpr uint32_t SIF_CMD_RPC_CALL     = 0x8000000Au;
constexpr uint32_t SIF_CMD_RPC_RDATA    = 0x8000000Cu;

// Virtual rom0:ROMVER (USA PS2 SCPH-39001 v1.60 — satisfies both libmc and libgraph syscall 0x80)
constexpr char kRomVerStr[] = "0160AC20020426";

} // namespace

// ============================================================================
// Iso9660Reader Implementation (fast thread-safe pread + cached directory tree)
// ============================================================================

struct Iso9660Reader::Impl {
    int fd = -1;
    uint32_t sectors = 0;
    std::unordered_map<std::string, IsoFileEntry> entries;
    std::unordered_map<std::string, IsoFileEntry> by_basename;

    static constexpr uint32_t kMaxIsoDirDepth        = 32u;
    static constexpr size_t   kMaxIsoVisitedDirs     = 65536u;
    static constexpr size_t   kMaxIsoEntries         = 262144u;
    static constexpr uint32_t kMaxIsoSectorsPerRead  = 65536u;               // 128 MiB cap
    static constexpr size_t   kMaxIsoBytesPerRead    = 128u * 1024u * 1024u; // 128 MiB cap

    bool pread_exact(uint64_t offset, size_t len, void* dst) const {
        if (fd < 0 || !dst) return false;
        if (len == 0) return true;
        if (offset > static_cast<uint64_t>(std::numeric_limits<off_t>::max()) ||
            len > static_cast<uint64_t>(std::numeric_limits<off_t>::max()) - offset) {
            std::memset(dst, 0, len);
            return false;
        }
        uint8_t* out = static_cast<uint8_t*>(dst);
        size_t done = 0;
        while (done < len) {
            const ssize_t r = ::pread(fd, out + done, len - done, static_cast<off_t>(offset + done));
            if (r < 0) {
                if (errno == EINTR) continue;
                std::memset(out + done, 0, len - done);
                return done > 0;
            }
            if (r == 0) {
                std::memset(out + done, 0, len - done);
                return done > 0;
            }
            done += static_cast<size_t>(r);
        }
        return true;
    }

    void walk_dir(uint32_t lba, uint32_t dir_size, const std::string& prefix,
                  std::unordered_set<uint32_t>& visited_lbas, uint32_t depth = 0) {
        if (dir_size == 0 || dir_size > 16u * 1024u * 1024u) return;
        if (depth > kMaxIsoDirDepth || visited_lbas.size() >= kMaxIsoVisitedDirs || entries.size() >= kMaxIsoEntries) {
            return;
        }
        if (!visited_lbas.insert(lba).second) return; // Prevent cyclic directory graphs (e.g. A->B->A)

        std::vector<uint8_t> buf(dir_size);
        if (!pread_exact(static_cast<uint64_t>(lba) * 2048ULL, dir_size, buf.data())) return;

        size_t pos = 0;
        while (pos < buf.size() && entries.size() < kMaxIsoEntries) {
            const uint8_t rec_len = buf[pos];
            if (rec_len == 0) {
                const size_t next_sec = ((pos / 2048u) + 1u) * 2048u;
                if (next_sec >= buf.size()) break;
                pos = next_sec;
                continue;
            }
            if (rec_len < 34 || pos + rec_len > buf.size()) break;

            const uint32_t ext_lba  = rd32_le(&buf[pos + 2]);
            const uint32_t ext_size = rd32_le(&buf[pos + 10]);
            const uint8_t  flags    = buf[pos + 25];
            const uint8_t  name_len = buf[pos + 32];
            if (name_len > 0 && static_cast<uint32_t>(33u + name_len) <= static_cast<uint32_t>(rec_len)) {
                const uint8_t first = buf[pos + 33];
                if (!(name_len == 1 && (first == 0 || first == 1))) {
                    std::string raw_name(reinterpret_cast<const char*>(&buf[pos + 33]), name_len);
                    const std::string norm_name = normalize_iso_path(raw_name);
                    const std::string full = prefix.empty() ? norm_name : (prefix + "/" + norm_name);
                    const bool is_dir = (flags & 0x02u) != 0;

                    IsoFileEntry e{};
                    e.path   = full;
                    e.lba    = ext_lba;
                    e.size   = ext_size;
                    e.is_dir = is_dir;
                    entries[full] = e;
                    if (!is_dir && !norm_name.empty()) {
                        by_basename.emplace(norm_name, e);
                    }
                    if (is_dir && visited_lbas.find(ext_lba) == visited_lbas.end()) {
                        walk_dir(ext_lba, ext_size, full, visited_lbas, depth + 1u);
                    }
                }
            }
            pos += rec_len;
        }
    }
};

Iso9660Reader::Iso9660Reader() : impl_(std::make_unique<Impl>()) {}
Iso9660Reader::~Iso9660Reader() { close(); }

bool Iso9660Reader::open(const std::string& iso_path) {
    close();
    const int fd = ::open(iso_path.c_str(), O_RDONLY);
    if (fd < 0) return false;
    impl_->fd = fd;

    uint8_t pvd[2048];
    if (!impl_->pread_exact(16ULL * 2048ULL, sizeof(pvd), pvd)) {
        close();
        return false;
    }
    if (pvd[0] != 1 || std::memcmp(pvd + 1, "CD001", 5) != 0) {
        close();
        return false;
    }

    impl_->sectors = rd32_le(pvd + 80);
    const uint32_t root_lba  = rd32_le(pvd + 156 + 2);
    const uint32_t root_size = rd32_le(pvd + 156 + 10);
    std::unordered_set<uint32_t> visited_lbas;
    impl_->walk_dir(root_lba, root_size, "", visited_lbas, 0u);
    log_msg(LogLevel::Info, "iso9660", "Mounted '%s' (%u sectors, %zu entries)",
            iso_path.c_str(), impl_->sectors, impl_->entries.size());
    return true;
}

void Iso9660Reader::close() {
    if (impl_->fd >= 0) {
        ::close(impl_->fd);
        impl_->fd = -1;
    }
    impl_->sectors = 0;
    impl_->entries.clear();
    impl_->by_basename.clear();
}

bool Iso9660Reader::is_open() const noexcept { return impl_->fd >= 0; }
uint32_t Iso9660Reader::total_sectors() const noexcept { return impl_->sectors; }

bool Iso9660Reader::find_file(const std::string& ps2_path, IsoFileEntry& out) const {
    if (impl_->fd < 0) return false;
    const std::string norm = normalize_iso_path(ps2_path);
    auto it = impl_->entries.find(norm);
    if (it != impl_->entries.end()) {
        out = it->second;
        return true;
    }
    // Fallback to basename lookup (handles short filename queries)
    const size_t slash = norm.rfind('/');
    const std::string base = (slash == std::string::npos) ? norm : norm.substr(slash + 1);
    auto it2 = impl_->by_basename.find(base);
    if (it2 != impl_->by_basename.end()) {
        out = it2->second;
        return true;
    }
    return false;
}

bool Iso9660Reader::read_sectors(uint32_t lba, uint32_t sector_count, void* dst) const {
    if (impl_->fd < 0 || !dst || sector_count == 0 || sector_count > Impl::kMaxIsoSectorsPerRead) return false;
    if (impl_->sectors > 0 && static_cast<uint64_t>(lba) + sector_count > impl_->sectors) return false;
    return impl_->pread_exact(static_cast<uint64_t>(lba) * 2048ULL,
                              static_cast<size_t>(sector_count) * 2048u, dst);
}

bool Iso9660Reader::read_bytes(uint64_t byte_offset, size_t byte_len, void* dst) const {
    if (impl_->fd < 0 || !dst || byte_len == 0 || byte_len > Impl::kMaxIsoBytesPerRead) return false;
    return impl_->pread_exact(byte_offset, byte_len, dst);
}

bool Iso9660Reader::read_file(const std::string& ps2_path, std::vector<uint8_t>& out) const {
    IsoFileEntry e{};
    if (!find_file(ps2_path, e) || e.is_dir) return false;
    if (e.size > Impl::kMaxIsoBytesPerRead) return false;
    out.resize(e.size);
    if (e.size == 0) return true;
    return read_bytes(static_cast<uint64_t>(e.lba) * 2048ULL, e.size, out.data());
}

// ============================================================================
// IopSif Implementation (All 14 COD3 SIDs + Virtual MC + Treyarch LIQUID_F)
// ============================================================================

namespace {

struct BoundRpcServer {
    uint32_t sid           = 0;
    uint32_t server_handle = 0;
    uint32_t iop_buff      = 0;
    uint32_t iop_cbuff     = 0;
};

// FILEIO open file descriptor (supports rom0:ROMVER, cdrom0:, host0:, mc0:/mc1:)
struct FioFile {
    bool                 used      = false;
    bool                 is_romver = false;
    bool                 is_iso    = false;
    uint32_t             iso_lba   = 0;
    uint32_t             iso_size  = 0;
    int64_t              pos       = 0;
    std::fstream         host_fs;
    std::filesystem::path host_path;
};

// Virtual Memory Card open file descriptor
struct McFile {
    bool                  used  = false;
    int                   port  = 0;
    int                   slot  = 0;
    uint32_t              flags = 0;
    std::filesystem::path path;
    std::fstream          fs;
};

// PADMAN opened port/slot state
struct PadPort {
    bool     opened     = false;
    uint32_t ee_dma_buf = 0;
    uint32_t frame      = 0;
    uint8_t  mode_id    = 0x79; // DualShock 2 analog + pressure
    uint8_t  act_align[6] = { 0, 1, 0xFF, 0xFF, 0xFF, 0xFF };
};

// Treyarch LIQUID_F.IRX (NFL File Streamer + NSL SPU2 Audio Server) state
struct LiqdFile {
    bool                 used    = false;
    bool                 is_iso  = false;
    uint32_t             lba     = 0;
    uint32_t             size    = 0;
    std::string          name;
    std::filesystem::path host_path;
};

struct LiqdRequest {
    uint32_t req_id        = 0;
    uint32_t file_handle   = 0;
    uint32_t ee_dst        = 0;
    uint32_t callback_fn   = 0;
    uint32_t bytes_done    = 0;
    uint32_t byte_size     = 0;
    uint32_t file_offset   = 0;
    uint32_t user_data     = 0;
    uint32_t callback_arg  = 0;
    uint8_t  in_use        = 0;
    uint8_t  completed     = 0;
    uint8_t  active        = 0;
    uint8_t  canceled      = 0;
    uint8_t  err1          = 0;
    uint8_t  err2          = 0;
    uint8_t  priority      = 0;
};

struct LiqdStreamer {
    bool     used         = false;
    uint32_t buf_size     = 0;
    uint32_t chunk_align  = 2048;
    uint8_t  priority     = 0;
    size_t   alloc_cursor = 0;
    size_t   poll_cursor  = 0;
    std::array<LiqdRequest, 128> requests{};
};

// Treyarch LIQUID_F NSL double-buffered 4096-byte (2x2048) SPU2 audio stream channel
struct LiqdAudioStream {
    uint32_t state        = 0; // 0=idle, 2=preload, 3=ready, 4=playing, 5=finished, 6=error
    uint32_t file_handle  = 0;
    uint32_t file_offset  = 0;
    uint32_t total_bytes  = 0; // Per-channel ADPCM bytes
    uint32_t cur_pos      = 0; // Per-channel byte offset streamed so far
    uint8_t  num_channels = 0; // 1=mono, 2=stereo
    uint8_t  voice_idx    = 0; // Primary voice index (0..47) monitored via NAX
    uint8_t  loop         = 0;
    uint8_t  next_half    = 0; // 0 or 1 (which 2048-byte half-buffer to refill next)
    uint32_t spu_buf[2]   = {};
};

} // namespace

struct IopSif::Impl {
    Iso9660Reader iso_reader;
    InputProviderFn input_provider;

    // Virtual Memory Card directories & host0 root
    std::filesystem::path mc_dir[2];
    std::string           mc_cwd[2] = { "/", "/" };
    std::filesystem::path host_dir;

    // SBUS / SIF registers
    uint32_t mscom = 0;
    uint32_t smcom = 0;
    uint32_t msflg = 0;
    uint32_t smflg = SIF_STAT_READY;
    uint32_t ctrl  = 0;
    uint32_t bd6   = 0;

    std::array<uint32_t, 32> sif_regs{};
    uint32_t ee_sif0_buf  = 0;          // EE SIF0 receive command buffer VA
    uint32_t iop_sif1_buf = 0x00030000u; // IOP SIF1 receive command buffer addr
    int32_t  next_dma_id  = 1;

    // SIF0 outgoing FIFO (DMAC CH5 chain packets: 16-byte DMAtag + payload qwords)
    std::deque<uint8_t> sif0_fifo;

    // Bound RPC servers & IOP heap allocator (0x00080000..0x001E0000 in 2 MiB IOP RAM)
    std::vector<BoundRpcServer> bound_servers;
    uint32_t iop_heap_cursor = 0x00080000u;
    uint32_t liqd_pool_cursor = 0x00040000u;

    // Subsystem tables
    std::array<FioFile, 64>  fio_files{};
    std::array<McFile, 32>   mc_files{};
    std::unordered_map<std::string, int32_t> loaded_modules;
    int32_t next_module_id = 1;

    // CDVD state
    int32_t  cd_error      = 0;
    uint32_t cd_st_lba     = 0;
    uint32_t cd_st_active  = 0;

    // PADMAN state (2 ports x 1 slot)
    PadPort pads[2]{};

    // LIQUID_F ("LIQD") NFL + NSL state
    std::array<LiqdFile, 64>        liqd_files{};
    std::array<LiqdStreamer, 16>    liqd_streamers{};
    std::array<LiqdAudioStream, 16> liqd_audio_streams{}; // indices 1..15
    bool     liqd_spu_upload_active = false;
    bool     liqd_spu_upload_done   = false;
    uint32_t liqd_spu_upload_total  = 0;

    // Reusable RPC reply buffer (avoids per-call heap allocations on hot PollStatus / NSL calls)
    std::vector<uint8_t> rpc_reply_scratch;

    void reset() {
        mscom = smcom = msflg = ctrl = bd6 = 0;
        smflg = SIF_STAT_READY;
        sif_regs.fill(0);
        ee_sif0_buf = 0;
        next_dma_id = 1;
        sif0_fifo.clear();
        bound_servers.clear();
        iop_heap_cursor = 0x00080000u;
        liqd_pool_cursor = 0x00040000u;

        for (auto& f : fio_files) {
            if (f.host_fs.is_open()) f.host_fs.close();
            f = FioFile{};
        }
        for (auto& f : mc_files) {
            if (f.fs.is_open()) f.fs.close();
            f = McFile{};
        }
        loaded_modules.clear();
        next_module_id = 1;
        cd_error = 0;
        cd_st_lba = 0;
        cd_st_active = 0;
        pads[0] = PadPort{};
        pads[1] = PadPort{};
        for (auto& f : liqd_files) f = LiqdFile{};
        for (auto& s : liqd_streamers) s = LiqdStreamer{};
        for (auto& a : liqd_audio_streams) a = LiqdAudioStream{};
        liqd_spu_upload_active = false;
        liqd_spu_upload_done = false;
        liqd_spu_upload_total = 0;
        mc_cwd[0] = "/";
        mc_cwd[1] = "/";
        rpc_reply_scratch.clear();
    }

    // Ensure virtual MC directory exists on host filesystem
    std::filesystem::path ensure_mc_root(int port) {
        const int p = (port == 1) ? 1 : 0;
        if (mc_dir[p].empty()) {
            mc_dir[p] = std::filesystem::temp_directory_path() / (p == 0 ? "cod3_native_mc0" : "cod3_native_mc1");
        }
        std::error_code ec;
        std::filesystem::create_directories(mc_dir[p], ec);
        return mc_dir[p];
    }

    // Read bytes from an open LIQUID_F file handle (ISO9660 or host0)
    bool liqd_read_file_bytes(uint32_t fh, uint64_t offset, uint32_t size, void* dst) {
        if (fh >= liqd_files.size() || !liqd_files[fh].used || !dst || size == 0) return false;
        const LiqdFile& lf = liqd_files[fh];
        if (lf.is_iso) {
            const uint64_t base = static_cast<uint64_t>(lf.lba) * 2048ULL;
            return iso_reader.read_bytes(base + offset, size, dst);
        }
        std::ifstream ifs(lf.host_path, std::ios::binary);
        if (!ifs) return false;
        ifs.seekg(static_cast<std::streamoff>(offset));
        ifs.read(static_cast<char*>(dst), static_cast<std::streamsize>(size));
        const std::streamsize got = ifs.gcount();
        if (got < static_cast<std::streamsize>(size)) {
            std::memset(static_cast<uint8_t*>(dst) + got, 0, size - static_cast<size_t>(got));
        }
        return got > 0;
    }

    // Write one 2048-byte half-buffer per channel for a LIQUID_F NSL audio stream into SPU2 RAM
    // Matches LIQUID_F.IRX @ 0x3F78 & 0x415C!
    void liqd_write_stream_half(LiqdAudioStream& st, uint8_t half, Spu2* spu2) {
        if (!spu2 || st.num_channels == 0 || st.num_channels > 2) return;
        const size_t chunk_bytes = static_cast<size_t>(st.num_channels) * 2048u;
        uint8_t chunk[4096] = {};
        const bool past_eof = (st.loop == 0 && st.cur_pos >= st.total_bytes);
        if (!past_eof) {
            const uint64_t file_off = static_cast<uint64_t>(st.file_offset) +
                                      static_cast<uint64_t>(st.cur_pos) * st.num_channels;
            liqd_read_file_bytes(st.file_handle, file_off, static_cast<uint32_t>(chunk_bytes), chunk);
        }

        for (uint8_t ch = 0; ch < st.num_channels; ++ch) {
            uint8_t* buf = chunk + static_cast<size_t>(ch) * 2048u;
            // Set ADPCM loop flag = 2 on all 128 blocks in this 2048-byte half-buffer
            for (size_t b = 0; b < 2048; b += 16) {
                buf[b + 1] = 2u;
            }
            if (half == 0) {
                buf[1]    = 6u; // LOOP_START | LOOP on first block of half 0
                buf[17]   = 2u;
                buf[2033] = 2u;
            } else {
                buf[1]    = 2u;
                buf[17]   = 2u;
                buf[2033] = 3u; // LOOP_END | LOOP on last block of half 1 (loops back to half 0!)
            }
            // If reaching or past end of non-looping stream, inject silent self-loop block (0x00, 0x07, 0...)
            if (past_eof) {
                std::memset(buf, 0, 2048u);
                buf[1] = 7u;
            } else if (st.loop == 0 && st.cur_pos + 2048u >= st.total_bytes) {
                const uint32_t rem = st.total_bytes - st.cur_pos;
                const uint32_t end_off = (rem >= 2048u) ? 2032u : (rem & 0x7F0u);
                std::memset(buf + end_off, 0, 2048u - end_off);
                buf[end_off + 1] = 7u;
            }
            const uint32_t spu_dst = st.spu_buf[ch] + (static_cast<uint32_t>(half) << 11);
            spu2->write_ram(spu_dst, buf, 2048u);
        }

        st.cur_pos += 2048u;
        if (st.cur_pos >= st.total_bytes && st.loop) {
            st.cur_pos = 0;
        }
    }

    // Advance all active LIQUID_F NSL audio streams based on SPU2 NAX position
    void tick_liqd_audio_streams(Spu2* spu2) {
        if (!spu2) return;
        for (size_t i = 1; i < 16; ++i) {
            LiqdAudioStream& st = liqd_audio_streams[i];
            if (st.state == 2u) {
                // Preload both halves and unconditionally transition to state 3 (ready for EE key-on!)
                // Matches LIQUID_F.IRX @ 0x41E8..0x4218 (even when total_bytes <= 4096).
                st.cur_pos = 0;
                st.next_half = 0;
                liqd_write_stream_half(st, 0, spu2);
                liqd_write_stream_half(st, 1, spu2);
                st.state = 3u;
            } else if (st.state == 4u) {
                // Playing: poll NAX on primary voice and refill whichever 2048-byte half just finished
                if (st.voice_idx >= 48u) continue;
                const uint16_t core = (st.voice_idx >= 24) ? 1u : 0u;
                const uint16_t voice = (st.voice_idx >= 24) ? static_cast<uint16_t>(st.voice_idx - 24)
                                                            : static_cast<uint16_t>(st.voice_idx);
                const uint16_t reg = static_cast<uint16_t>(0x2240u | (voice << 1) | core);
                const uint32_t nax = spu2->get_addr(reg);
                const uint32_t mid = st.spu_buf[0] + 2048u;
                if (st.next_half == 0 && nax >= mid) {
                    liqd_write_stream_half(st, 0, spu2);
                    st.next_half = 1;
                } else if (st.next_half == 1 && nax < mid) {
                    liqd_write_stream_half(st, 1, spu2);
                    st.next_half = 0;
                }
                // Once all audio + 0x07 silent terminator are written to SPU2 RAM, report state 5 (EOF)
                // so EE stops the voice cleanly as soon as SPU2 raises ENDX (LIQUID_F.IRX @ 0x4384).
                if (st.loop == 0 && st.cur_pos >= st.total_bytes) {
                    st.state = 5u;
                }
            }
        }
    }

    // Write DualShock 2 state into a PADMAN 256-byte EE DMA double-buffer
    void write_pad_dma_buf(Machine& m, int port) {
        if (port < 0 || port >= 2 || !pads[port].opened || !m.mem) return;
        PadPort& pp = pads[port];
        if (pp.ee_dma_buf == 0) return;

        PadState ps{};
        if (input_provider) {
            ps = input_provider(port);
        } else if (m.platform) {
            ps = m.platform->poll_pad(port);
        } else {
            ps.connected = (port == 0);
        }

        // Write next slot (alternating 0 / 128) with incremented frame counter at +88
        pp.frame++;
        const uint32_t slot_off = (pp.frame & 1u) ? 128u : 0u;
        uint8_t buf[128] = {};

        // Raw DualShock 2 response payload (bytes 0..31)
        buf[0] = ps.connected ? 0x00u : 0xFFu; // 0 = ok
        buf[1] = pp.mode_id;                   // 0x79 = DualShock 2 analog + pressure
        const uint16_t btns = ps.ps2_buttons_active_low();
        buf[2] = static_cast<uint8_t>(btns & 0xFFu);
        buf[3] = static_cast<uint8_t>(btns >> 8);
        buf[4] = ps.rx;
        buf[5] = ps.ry;
        buf[6] = ps.lx;
        buf[7] = ps.ly;
        // Pressure bytes (bytes 8..19): derive 0xFF for pressed buttons if pressure not set explicitly
        static constexpr uint16_t kPressBtnMap[12] = {
            Ds2Btn::RIGHT, Ds2Btn::LEFT, Ds2Btn::UP, Ds2Btn::DOWN,
            Ds2Btn::TRIANGLE, Ds2Btn::CIRCLE, Ds2Btn::CROSS, Ds2Btn::SQUARE,
            Ds2Btn::L1, Ds2Btn::R1, Ds2Btn::L2, Ds2Btn::R2
        };
        for (int i = 0; i < 12; ++i) {
            uint8_t pval = ps.pressure[i];
            if (pval == 0 && (ps.buttons & kPressBtnMap[i])) pval = 0xFFu;
            buf[8 + i] = pval;
        }

        // SDK 3.0.0 pad_data metadata fields (verified against SLUS_214.26 @ 0x003EFFB0..0x003F0940)
        // +0x20 (32..39): modeTable[4] (u16: 4=Digital, 7=DualShock 2)
        wr16_le(buf + 32, 4u);
        wr16_le(buf + 34, 7u);
        // +0x30 (48..55): actInfo[2][4] (small & large actuators, read by scePadInfoAct @ 0x003F05C0)
        static constexpr uint8_t kActInfo[8] = { 0, 1, 1, 0, 0, 1, 1, 0 };
        std::memcpy(buf + 48, kActInfo, sizeof(kActInfo));

        wr32_le(buf + 88, pp.frame);                      // +0x58: frame counter (compared between slot 0 & 1)
        wr32_le(buf + 96, 32u);                           // +0x60: length = 32 bytes (used by padRead memcpy)
        buf[100] = ps.connected ? 2u : 0u;                // +0x64: modeConfig (>=2 checked @ 0x003F0548/0x003F07DC)
        buf[101] = ps.connected ? 7u : 0u;                // +0x65: modeCurId (7 = DualShock 2)
        buf[102] = ps.connected ? 2u : 0u;                // +0x66: pressCap (>=2 checked @ 0x003F07F4)
        buf[103] = ps.connected ? 2u : 0u;                // +0x67: modeTableNum
        buf[104] = ps.connected ? 7u : 0u;                // +0x68: modeCurId mirror
        buf[105] = ps.connected ? 1u : 0u;                // +0x69: modeCurOffs (index 1 = DS2)
        buf[106] = ps.connected ? 2u : 0u;                // +0x6A: actData (2 actuators @ 0x003F0558)
        buf[112] = ps.connected ? 6u : 0u;                // +0x70: state (6 = PAD_STATE_STABLE, 0 = DISCONN)
        buf[113] = 0u;                                    // +0x71: reqState (0 = PAD_RSTAT_COMPLETE @ 0x003F03A8)
        buf[114] = ps.connected ? 1u : 0u;                // +0x72: ok (1 = ready @ 0x003F0538/0x003F06F0/0x003F07D0)
        // +0x79..+0x7C (121..124): buttonInfo = 0x0003FFFF (checked by scePadInfoPressMode @ 0x003F0804/0x003F0930)
        if (ps.connected) {
            buf[121] = 0xFFu;
            buf[122] = 0xFFu;
            buf[123] = 0x03u;
            buf[124] = 0x00u;
        }

        const uint32_t dst_pa = (pp.ee_dma_buf + slot_off) & EE_RAM_MASK;
        m.mem->write_ram_bulk(dst_pa, buf, sizeof(buf));
    }

    // Deliver a SIF0 command packet (e.g., SifRpcRendPkt_t 0x80000008) from IOP to EE
    void send_sif0_packet(Machine& m, const uint8_t* pkt, size_t pkt_len) {
        if (!m.mem || !pkt || pkt_len == 0) return;

        // Align packet length to 16 bytes (1 quadword granularity)
        const size_t aligned_len = (pkt_len + 15u) & ~size_t(15u);
        const uint32_t qwc = static_cast<uint32_t>(aligned_len / 16u);
        const uint32_t dest_pa = ee_sif0_buf & EE_RAM_MASK;

        if (m.dmac) {
            // Queue standard PS2 SIF0 chain DMA tag (ID=END(7) + IRQ(bit 31)) + aligned payload qwords
            // Matches dmac.cpp CH5 (SIF0) contract: [16B DMAtag + QWC*16 payload]
            uint8_t tag[16] = {};
            wr32_le(tag + 0, (qwc & 0xFFFFu) | (7u << 28) | (1u << 31));
            wr32_le(tag + 4, dest_pa);
            for (size_t i = 0; i < 16; ++i) sif0_fifo.push_back(tag[i]);
            for (size_t i = 0; i < pkt_len; ++i) sif0_fifo.push_back(pkt[i]);
            for (size_t i = pkt_len; i < aligned_len; ++i) sif0_fifo.push_back(0);
            if ((m.dmac->channel(DmaChannelId::SIF0).chcr & 0x100u) != 0) {
                m.dmac->kick_sif0();
            }
        } else {
            // Direct fallback (standalone unit tests without DMAC)
            if (ee_sif0_buf != 0) {
                m.mem->write_ram_bulk(dest_pa, pkt, pkt_len);
            }
            if (m.kernel) {
                m.kernel->raise_dmac(static_cast<uint32_t>(DmaChannelId::SIF0));
            }
        }
    }

    // Dispatch a single SIF RPC call for any bound Server ID and return reply bytes
    void dispatch_rpc(Machine& m, uint32_t sid, uint32_t fno,
                      const uint8_t* send_buf, uint32_t ssize,
                      std::vector<uint8_t>& reply_out, uint32_t rsize) {
        const uint32_t safe_rsize = std::min<uint32_t>(rsize, EE_RAM_SIZE);
        reply_out.assign(safe_rsize, 0);
        auto wr_ret_i32 = [&](int32_t v, size_t off = 0) {
            if (off + 4 <= reply_out.size()) wr32_le(reply_out.data() + off, static_cast<uint32_t>(v));
        };
        auto wr_ret_u32 = [&](uint32_t v, size_t off = 0) {
            if (off + 4 <= reply_out.size()) wr32_le(reply_out.data() + off, v);
        };
        auto rd_in_u32 = [&](size_t off) -> uint32_t {
            return (send_buf && off + 4 <= ssize) ? rd32_le(send_buf + off) : 0u;
        };
        auto rd_in_str = [&](size_t off, size_t max_len) -> std::string {
            if (!send_buf || off >= ssize) return {};
            const size_t avail = std::min<size_t>(max_len, ssize - off);
            size_t len = 0;
            while (len < avail && send_buf[off + len] != '\0') ++len;
            return std::string(reinterpret_cast<const char*>(send_buf + off), len);
        };

        switch (sid) {
            // -------------------- FILEIO (0x80000001) --------------------
            case SifSid::FILEIO: {
                switch (fno) {
                    case 0: { // fioOpen: in[0]=mode, in+4=path
                        const uint32_t mode = rd_in_u32(0);
                        const std::string path = rd_in_str(4, 256);
                        int fd = -1;
                        for (size_t i = 3; i < fio_files.size(); ++i) {
                            if (!fio_files[i].used) { fd = static_cast<int>(i); break; }
                        }
                        if (fd < 0) { wr_ret_i32(-1); break; }

                        std::string upper = path;
                        for (char& c : upper) c = static_cast<char>(std::toupper(static_cast<unsigned char>(c)));

                        FioFile& f = fio_files[static_cast<size_t>(fd)];
                        f = FioFile{};

                        if (upper.find("ROM0:ROMVER") != std::string::npos || upper == "ROMVER") {
                            f.used = true;
                            f.is_romver = true;
                            f.pos = 0;
                            wr_ret_i32(fd);
                            break;
                        }

                        if (upper.rfind("MC0:", 0) == 0 || upper.rfind("MC1:", 0) == 0) {
                            const int port = (upper[2] == '1') ? 1 : 0;
                            std::filesystem::path full;
                            if (!resolve_contained_path(ensure_mc_root(port), "/", path, full, false)) {
                                wr_ret_i32(-2);
                                break;
                            }
                            std::error_code ec;
                            if (std::filesystem::is_directory(full, ec)) {
                                wr_ret_i32(-2);
                                break;
                            }
                            std::ios::openmode om = std::ios::binary;
                            if (mode & 0x0002u) om |= std::ios::out;
                            if ((mode & 0x0001u) || !(mode & 0x0002u)) om |= std::ios::in;
                            if (mode & 0x0400u) om |= std::ios::trunc;
                            if (mode & 0x0200u) {
                                std::filesystem::create_directories(full.parent_path(), ec);
                                if (!std::filesystem::exists(full, ec)) {
                                    std::ofstream tmp(full, std::ios::binary);
                                }
                            }
                            f.host_fs.open(full, om);
                            if (f.host_fs.is_open()) {
                                f.used = true;
                                f.host_path = full;
                                wr_ret_i32(fd);
                            } else {
                                wr_ret_i32(-2);
                            }
                            break;
                        }

                        // Try host0 directory first if prefix is host0: and host_dir is set
                        if ((upper.rfind("HOST0:", 0) == 0 || upper.rfind("HOST:", 0) == 0) && !host_dir.empty()) {
                            std::filesystem::path full;
                            std::error_code ec;
                            if (resolve_contained_path(host_dir, "/", path, full, false) &&
                                std::filesystem::is_regular_file(full, ec)) {
                                f.host_fs.open(full, std::ios::binary | std::ios::in);
                                if (f.host_fs.is_open()) {
                                    f.used = true;
                                    f.host_path = full;
                                    wr_ret_i32(fd);
                                    break;
                                }
                            }
                        }

                        // ISO9660 lookup (cdrom0:, cdrom:, or host0: fallback to disc!)
                        IsoFileEntry entry{};
                        if (iso_reader.find_file(path, entry) && !entry.is_dir) {
                            f.used = true;
                            f.is_iso = true;
                            f.iso_lba = entry.lba;
                            f.iso_size = entry.size;
                            f.pos = 0;
                            wr_ret_i32(fd);
                        } else {
                            wr_ret_i32(-2); // ENOENT
                        }
                        break;
                    }
                    case 1: { // fioClose: in[0]=fd
                        const uint32_t fd = rd_in_u32(0);
                        if (fd < fio_files.size() && fio_files[fd].used) {
                            if (fio_files[fd].host_fs.is_open()) fio_files[fd].host_fs.close();
                            fio_files[fd] = FioFile{};
                            wr_ret_i32(0);
                        } else {
                            wr_ret_i32(-1);
                        }
                        break;
                    }
                    case 2: { // fioRead: in[0]=fd, in[1]=ee_dst, in[2]=size, in[3]=read_end_param_va
                        const uint32_t fd = rd_in_u32(0);
                        const uint32_t ee_dst = rd_in_u32(4);
                        const uint32_t size = rd_in_u32(8);
                        const uint32_t end_param = rd_in_u32(12);
                        if (fd >= fio_files.size() || !fio_files[fd].used || !m.mem || !m.mem->ram()) {
                            wr_ret_i32(-1);
                            break;
                        }
                        FioFile& f = fio_files[fd];
                        int32_t got = 0;
                        if (ee_dst != 0 && size > 0) {
                            const uint32_t dst_pa = ee_dst & EE_RAM_MASK;
                            const uint32_t copy_len = std::min<uint32_t>(size, EE_RAM_SIZE - dst_pa);
                            uint8_t* dst_ptr = m.mem->ram() + dst_pa;
                            if (f.is_romver) {
                                // Serve 15 bytes including NUL terminator (SLUS_214.26 @ 0x003EED60 parses &buf[len-9])
                                const size_t total = sizeof(kRomVerStr);
                                if (f.pos < static_cast<int64_t>(total)) {
                                    got = static_cast<int32_t>(std::min<size_t>(copy_len, total - static_cast<size_t>(f.pos)));
                                    if (got > 0) {
                                        std::memcpy(dst_ptr, kRomVerStr + f.pos, static_cast<size_t>(got));
                                        f.pos += got;
                                    }
                                }
                            } else if (f.is_iso) {
                                if (f.pos < static_cast<int64_t>(f.iso_size)) {
                                    got = static_cast<int32_t>(std::min<size_t>(copy_len, f.iso_size - static_cast<size_t>(f.pos)));
                                    if (got > 0) {
                                        const uint64_t off = static_cast<uint64_t>(f.iso_lba) * 2048ULL + static_cast<uint64_t>(f.pos);
                                        iso_reader.read_bytes(off, static_cast<size_t>(got), dst_ptr);
                                        f.pos += got;
                                    }
                                }
                            } else if (f.host_fs.is_open()) {
                                f.host_fs.read(reinterpret_cast<char*>(dst_ptr), static_cast<std::streamsize>(copy_len));
                                got = static_cast<int32_t>(f.host_fs.gcount());
                                f.host_fs.clear();
                                f.pos += got;
                            }
                            if (got > 0) {
                                m.mem->invalidate_code_range(dst_pa, static_cast<uint32_t>(got));
                            }
                        }
                        if (end_param != 0) {
                            uint8_t zeros[16] = {};
                            m.mem->write_ram_bulk(end_param & EE_RAM_MASK, zeros, sizeof(zeros));
                        }
                        wr_ret_i32(got);
                        break;
                    }
                    case 3: { // fioWrite: in[0]=fd, in[1]=ee_src, in[2]=size, in[3]=mis_size, in[4..]=mis_buf
                        const uint32_t fd = rd_in_u32(0);
                        const uint32_t ee_src = rd_in_u32(4);
                        const uint32_t size = rd_in_u32(8);
                        if (fd == 1 || fd == 2) {
                            // stdout / stderr TTY output
                            wr_ret_i32(static_cast<int32_t>(size));
                            break;
                        }
                        if (fd < fio_files.size() && fio_files[fd].used && fio_files[fd].host_fs.is_open() && m.mem && m.mem->ram()) {
                            const uint32_t src_pa = ee_src & EE_RAM_MASK;
                            const uint32_t safe_size = std::min<uint32_t>(size, EE_RAM_SIZE - src_pa);
                            if (safe_size > 0) {
                                fio_files[fd].host_fs.write(reinterpret_cast<const char*>(m.mem->ram() + src_pa),
                                                            static_cast<std::streamsize>(safe_size));
                                fio_files[fd].host_fs.flush();
                                fio_files[fd].pos += safe_size;
                            }
                            wr_ret_i32(static_cast<int32_t>(safe_size));
                        } else {
                            wr_ret_i32(-1);
                        }
                        break;
                    }
                    case 4: { // fioLseek: in[0]=fd, in[1]=offset, in[2]=whence
                        const uint32_t fd = rd_in_u32(0);
                        const int32_t offset = static_cast<int32_t>(rd_in_u32(4));
                        const uint32_t whence = rd_in_u32(8);
                        if (fd >= fio_files.size() || !fio_files[fd].used) { wr_ret_i32(-1); break; }
                        FioFile& f = fio_files[fd];
                        int64_t end_sz = f.is_romver ? static_cast<int64_t>(sizeof(kRomVerStr))
                                                     : static_cast<int64_t>(f.iso_size);
                        if (!f.is_romver && !f.is_iso && f.host_fs.is_open()) {
                            std::error_code ec;
                            end_sz = static_cast<int64_t>(std::filesystem::file_size(f.host_path, ec));
                        }
                        int64_t np = f.pos;
                        if (whence == 0) np = offset;
                        else if (whence == 1) np = f.pos + offset;
                        else if (whence == 2) np = end_sz + offset;
                        f.pos = std::max<int64_t>(0, np);
                        if (f.host_fs.is_open()) {
                            f.host_fs.clear();
                            f.host_fs.seekg(static_cast<std::streamoff>(f.pos));
                            f.host_fs.seekp(static_cast<std::streamoff>(f.pos));
                        }
                        wr_ret_i32(static_cast<int32_t>(f.pos));
                        break;
                    }
                    default:
                        wr_ret_i32(0);
                        break;
                }
                break;
            }

            // -------------------- IOPHEAP (0x80000003) --------------------
            case SifSid::IOPHEAP: {
                switch (fno) {
                    case 1: { // sceSifAllocIopHeap(size)
                        const uint64_t raw_sz = rd_in_u32(0);
                        const uint64_t sz = (raw_sz + 15ULL) & ~15ULL;
                        if (sz <= 0x001E0000ULL &&
                            static_cast<uint64_t>(iop_heap_cursor) + sz <= 0x001E0000ULL) {
                            const uint32_t ptr = iop_heap_cursor;
                            iop_heap_cursor += static_cast<uint32_t>(sz);
                            wr_ret_u32(ptr);
                        } else {
                            wr_ret_u32(0);
                        }
                        break;
                    }
                    case 2: // sceSifFreeIopHeap
                        wr_ret_i32(0);
                        break;
                    case 4: // QueryMaxFreeMemSize
                    case 5: // QueryTotalFreeMemSize
                        wr_ret_u32(0x001E0000u - iop_heap_cursor);
                        break;
                    default:
                        wr_ret_i32(0);
                        break;
                }
                break;
            }

            // -------------------- LOADFILE (0x80000006) --------------------
            case SifSid::LOADFILE: {
                switch (fno) {
                    case 0x00:   // sceSifLoadModule: +8=path, out[0]=mod_id, out[1]=modres (0=RESIDENT_END)
                    case 0x06: { // sceSifLoadModuleBuffer
                        const std::string mod = rd_in_str(8, 256);
                        const std::string key = normalize_iso_path(mod);
                        auto it = loaded_modules.find(key);
                        int32_t mid = (it != loaded_modules.end()) ? it->second : (loaded_modules[key] = next_module_id++);
                        // Also index by module stem (e.g. "SIO2MAN") for sceSifSearchModuleByName
                        const size_t sl = key.rfind('/');
                        std::string stem = (sl == std::string::npos) ? key : key.substr(sl + 1);
                        const size_t dot = stem.rfind('.');
                        if (dot != std::string::npos) stem.resize(dot);
                        if (!stem.empty()) loaded_modules[stem] = mid;
                        log_msg(LogLevel::Info, "loadfile", "HLE LoadModule '%s' -> id=%d", mod.c_str(), mid);
                        wr_ret_i32(mid, 0);
                        wr_ret_i32(0, 4); // res = 0 (MODULE_RESIDENT_END)
                        break;
                    }
                    case 0x09:   // sceSifSearchModuleByName (verified SLUS_214.26 @ 0x00412A70)
                    case 0x0C: { // SearchModuleByName alias
                        const std::string mod = rd_in_str(8, 256);
                        const std::string key = normalize_iso_path(mod);
                        auto it = loaded_modules.find(key);
                        wr_ret_i32(it != loaded_modules.end() ? it->second : -202); // KE_UNKNOWN_MODULE
                        break;
                    }
                    case 0x0A: // StopModule
                    case 0x0B: // UnloadModule
                        wr_ret_i32(0);
                        break;
                    case 0xFF: // sceSifInitLoadFile version string: SLUS_214.26 compares against "3000"!
                        wr_ret_u32(0x30303033u); // "3000"
                        break;
                    default:
                        wr_ret_i32(0);
                        break;
                }
                break;
            }

            // -------------------- CDVD (0x80000592..0x8000059C) --------------------
            case SifSid::CDVD_INIT:
                wr_ret_i32(1);
                break;

            case SifSid::CDVD_DISKREADY:
            case SifSid::CDVD_SEARCHFILE: {
                // Note: In SLUS_214.26 SDK 3.0.0, 0x8000059A & 0x8000059C handle DiskReady (ssize<=4)
                // and SearchFile (ssize>=256 containing filename). Handle both cleanly by ssize!
                if (ssize <= 4) {
                    wr_ret_i32(2); // SCECdComplete
                } else {
                    const std::string path = rd_in_str(0, 256);
                    IsoFileEntry e{};
                    if (iso_reader.find_file(path, e)) {
                        // Return sceCdlFILE (36 bytes): lsn(0), size(4), name[16](8), date[8](24), + result=1
                        if (reply_out.size() >= 36) {
                            wr32_le(reply_out.data() + 0, e.lba);
                            wr32_le(reply_out.data() + 4, e.size);
                            const size_t sl = e.path.rfind('/');
                            const std::string base = (sl == std::string::npos) ? e.path : e.path.substr(sl + 1);
                            std::strncpy(reinterpret_cast<char*>(reply_out.data() + 8), base.c_str(), 15);
                        } else {
                            wr_ret_i32(1);
                        }
                    } else {
                        wr_ret_i32(0);
                    }
                }
                break;
            }

            case SifSid::CDVD_SCMD: {
                switch (fno) {
                    case 0x01: { // sceCdReadClock (status + 8-byte BCD sceCdCLOCK)
                        std::time_t now = std::time(nullptr);
                        std::tm lt{};
                        localtime_r(&now, &lt);
                        if (reply_out.size() >= 12) {
                            wr32_le(reply_out.data() + 0, 1u); // success
                            reply_out[4]  = 0; // stat
                            reply_out[5]  = to_bcd(lt.tm_sec);
                            reply_out[6]  = to_bcd(lt.tm_min);
                            reply_out[7]  = to_bcd(lt.tm_hour);
                            reply_out[8]  = 0;
                            reply_out[9]  = to_bcd(lt.tm_mday);
                            reply_out[10] = to_bcd(lt.tm_mon + 1);
                            reply_out[11] = to_bcd(lt.tm_year % 100);
                        }
                        break;
                    }
                    case 0x03: // sceCdGetDiskType -> SCECdPS2DVD (0x14)
                        wr_ret_i32(0x14);
                        break;
                    case 0x04: // sceCdGetError -> SCECdErNO (0)
                        wr_ret_i32(cd_error);
                        break;
                    case 0x05: // sceCdTrayReq -> closed (0)
                        wr_ret_i32(0, 0);
                        wr_ret_i32(0, 4);
                        break;
                    case 0x0E: // sceCdMmode / GetStatus -> SCECdStatPause (0x0A)
                        wr_ret_i32(0x0A);
                        break;
                    case 0x21: // sceCdTrayReq / AutoAdjust / Status
                        wr_ret_i32(1, 0);
                        wr_ret_i32(0, 4);
                        break;
                    default:
                        wr_ret_i32(1);
                        break;
                }
                break;
            }

            case SifSid::CDVD_NCMD: {
                switch (fno) {
                    case 0x01: { // sceCdRead: in[0]=lba, in[1]=sectors, in[2]=ee_buf, in[4]=endparam, in[5]=err_va
                        const uint32_t lba      = rd_in_u32(0);
                        const uint32_t sectors  = rd_in_u32(4);
                        const uint32_t ee_buf   = rd_in_u32(8);
                        const uint32_t endparam = rd_in_u32(16);
                        const uint32_t err_va   = rd_in_u32(20);
                        if (m.mem && m.mem->ram() && sectors > 0 && ee_buf != 0) {
                            const uint32_t max_sectors = EE_RAM_SIZE / 2048u;
                            if (sectors <= max_sectors) {
                                const uint32_t dst_pa = ee_buf & EE_RAM_MASK;
                                const uint32_t avail_bytes = EE_RAM_SIZE - dst_pa;
                                const uint32_t req_bytes = sectors * 2048u;
                                const uint32_t copy_bytes = std::min<uint32_t>(req_bytes, avail_bytes);
                                bool ok = false;
                                if (copy_bytes == req_bytes) {
                                    ok = iso_reader.read_sectors(lba, sectors, m.mem->ram() + dst_pa);
                                } else {
                                    const uint32_t total_sec = iso_reader.total_sectors();
                                    if (total_sec == 0 || static_cast<uint64_t>(lba) + sectors <= total_sec) {
                                        ok = iso_reader.read_bytes(static_cast<uint64_t>(lba) * 2048ULL,
                                                                   copy_bytes, m.mem->ram() + dst_pa);
                                    }
                                }
                                m.mem->invalidate_code_range(dst_pa, copy_bytes);
                                cd_error = ok ? 0 : 0x30; // 0 = SCECdErNO, 0x30 = Read error
                            } else {
                                cd_error = 0x30; // Out-of-bounds read request
                            }
                        }
                        // Zero unaligned fixup header so sceCdRead end_func @ 0x3F13D8 doesn't clobber ee_buf!
                        if (m.mem && endparam != 0) {
                            uint8_t zeros[16] = {};
                            m.mem->write_ram_bulk(endparam & EE_RAM_MASK, zeros, sizeof(zeros));
                        }
                        if (m.mem && err_va != 0) {
                            m.mem->write32(err_va, static_cast<uint32_t>(cd_error));
                        }
                        wr_ret_i32(1);
                        break;
                    }
                    case 0x10: // sceCdStStart
                        cd_st_lba = rd_in_u32(0);
                        cd_st_active = 1;
                        wr_ret_i32(1);
                        break;
                    case 0x11: { // sceCdStRead
                        const uint32_t sectors = rd_in_u32(0);
                        const uint32_t ee_buf  = rd_in_u32(4);
                        const uint32_t safe_sectors = std::min<uint32_t>(sectors, EE_RAM_SIZE / 2048u);
                        if (m.mem && m.mem->ram() && safe_sectors > 0 && ee_buf != 0) {
                            const uint32_t dst_pa = ee_buf & EE_RAM_MASK;
                            const uint32_t avail_bytes = EE_RAM_SIZE - dst_pa;
                            const uint32_t req_bytes = safe_sectors * 2048u;
                            const uint32_t copy_bytes = std::min<uint32_t>(req_bytes, avail_bytes);
                            if (copy_bytes == req_bytes) {
                                iso_reader.read_sectors(cd_st_lba, safe_sectors, m.mem->ram() + dst_pa);
                            } else {
                                const uint32_t total_sec = iso_reader.total_sectors();
                                if (total_sec == 0 || static_cast<uint64_t>(cd_st_lba) + safe_sectors <= total_sec) {
                                    iso_reader.read_bytes(static_cast<uint64_t>(cd_st_lba) * 2048ULL,
                                                          copy_bytes, m.mem->ram() + dst_pa);
                                }
                            }
                            m.mem->invalidate_code_range(dst_pa, copy_bytes);
                            cd_st_lba += safe_sectors;
                        }
                        wr_ret_i32(static_cast<int32_t>(safe_sectors));
                        break;
                    }
                    case 0x12: // sceCdStStop
                        cd_st_active = 0;
                        wr_ret_i32(1);
                        break;
                    case 0x13: // sceCdStSeek
                        cd_st_lba = rd_in_u32(0);
                        wr_ret_i32(1);
                        break;
                    default:
                        wr_ret_i32(1);
                        break;
                }
                break;
            }

            // -------------------- PADMAN (0x80000100 / 0x80000101 / 0x8000010F) --------------------
            case SifSid::PADMAN_0:
            case SifSid::PADMAN_1:
            case SifSid::PADMAN_EX: {
                // SDK 3.0.0 PADMAN sends fno=1 with sub-command in send_buf[0] and reads result in out[3] (offset 12)!
                const uint32_t cmd = rd_in_u32(0);
                const uint32_t port = rd_in_u32(4);
                const uint32_t slot = rd_in_u32(8);
                (void)slot;

                switch (cmd) {
                    case 0x01:   // scePadPortOpen (@ 0x003EFFE8): port=in[1], slot=in[2], ee_dma_buf=in[4]
                    case 0x80000100u: {
                        const uint32_t ee_buf = rd_in_u32(16);
                        if (port < 2) {
                            pads[port].opened = true;
                            pads[port].ee_dma_buf = ee_buf;
                            pads[port].frame = 0;
                            write_pad_dma_buf(m, static_cast<int>(port));
                            write_pad_dma_buf(m, static_cast<int>(port)); // Populate both double-buffer slots
                        }
                        wr_ret_i32(1, 12);                              // out[3] = 1 (success)
                        wr_ret_u32(0x00120000u + port * 0x100u, 20);    // out[5] = IOP pad buffer handle (@ 0x003F0064)
                        break;
                    }
                    case 0x06: // scePadSetMainMode (@ 0x003F0648): reads out[5] (@ 0x003F067C)
                        if (port < 2) {
                            const uint32_t mode = rd_in_u32(12);
                            pads[port].mode_id = (mode == 1) ? 0x79u : 0x41u;
                            write_pad_dma_buf(m, static_cast<int>(port));
                        }
                        wr_ret_i32(1, 12);
                        wr_ret_i32(1, 20);
                        break;
                    case 0x0A: // scePadSetButtonInfo / EnterPressMode (@ 0x003F0870): reads out[4] (@ 0x003F08A8)
                        if (port < 2 && send_buf && ssize >= 22) {
                            std::memcpy(pads[port].act_align, send_buf + 12, 6);
                        }
                        wr_ret_i32(1, 12);
                        wr_ret_i32(1, 16);
                        break;
                    case 0x0B: // PAD_RPCCMD_SET_ACTDIRECT (rumble!)
                        if (m.platform && port < 2 && send_buf && ssize >= 18) {
                            const uint8_t small_m = send_buf[12];
                            const uint8_t large_m = send_buf[13];
                            m.platform->set_rumble(static_cast<int>(port), small_m, large_m);
                        }
                        wr_ret_i32(1, 12);
                        break;
                    case 0x0E: // scePadPortClose (@ 0x003F0118)
                        if (port < 2) pads[port].opened = false;
                        wr_ret_i32(1, 12);
                        break;
                    case 0x0F: // scePadEnd (@ 0x003EFD5C)
                        pads[0].opened = false;
                        pads[1].opened = false;
                        wr_ret_i32(1, 12);
                        break;
                    case 0x10: // PAD_RPCCMD_INIT
                        wr_ret_i32(1, 12);
                        break;
                    case 0x12: // scePadGetModVersion -> MUST have (ver >> 8) == 4 for SLUS_214.26!
                        wr_ret_u32(0x0400u, 12);
                        break;
                    case 0x14: // scePadGetSlotMax (@ 0x003F0A48): reads out[2] (offset 8 @ 0x003F0A78)!
                        wr_ret_i32(1, 8);
                        wr_ret_i32(2, 12);
                        break;
                    case 0x18: // scePadGetPortMax / SlotMax
                        wr_ret_i32(2, 8);
                        wr_ret_i32(1, 12);
                        break;
                    case 0x20: // PAD_RPCCMD_SET_VREF / ENTER_PRESS_MODE
                        wr_ret_i32(1, 12);
                        wr_ret_i32(1, 16);
                        wr_ret_i32(1, 20);
                        break;
                    default:
                        wr_ret_i32(1, 12);
                        break;
                }
                break;
            }

            // -------------------- MCSERV / MCMAN (0x80000400) --------------------
            case SifSid::MCSERV: {
                // Normalize legacy 0x70..0x81 RPC codes to SDK 3.0.0 0x01..0x12
                uint32_t mc_cmd = fno;
                if (mc_cmd >= 0x70u && mc_cmd <= 0x82u) {
                    static constexpr uint32_t kLegacyMap[] = {
                        0xFE, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07,
                        0x0B, 0x0D, 0x0E, 0x0F, 0x10, 0x11, 0x12, 0x0C
                    };
                    const size_t idx = mc_cmd - 0x70u;
                    if (idx < sizeof(kLegacyMap) / sizeof(kLegacyMap[0])) mc_cmd = kLegacyMap[idx];
                }

                switch (mc_cmd) {
                    case 0xFE: { // MC_RPCCMD_INIT: SLUS_214.26 checks out[1] >= 522 && out[2] >= 526!
                        wr_ret_i32(0, 0);
                        wr_ret_u32(0x0310u, 4); // mcserv v3.10 (>= 522)
                        wr_ret_u32(0x0310u, 8); // mcman  v3.10 (>= 526)
                        break;
                    }
                    case 0x01: { // MC_RPCCMD_GET_INFO: in[1]=port, in[2]=slot, in[7]=ee_endparam
                        const uint32_t port = rd_in_u32(4);
                        const uint32_t endparam = rd_in_u32(28);
                        ensure_mc_root(static_cast<int>(port));
                        if (m.mem && endparam != 0) {
                            // Verified from SLUS_214.26 @ 0x003EAB00:
                            //   +0   = type (2 = PS2 Memory Card)
                            //   +4   = free clusters (7500)
                            //   +144 = formatted (1 = formatted!)
                            m.mem->write32(endparam + 0,   (port == 0) ? 2u : 0u);
                            m.mem->write32(endparam + 4,   (port == 0) ? 7500u : 0u);
                            m.mem->write32(endparam + 144, (port == 0) ? 1u : 0u);
                        }
                        // Return 0 (card present, same card) for port 0, -10 (no card) for port 1
                        wr_ret_i32((port == 0) ? 0 : -10);
                        break;
                    }
                    case 0x02: { // MC_RPCCMD_OPEN: mcNameParam: +0=port, +4=slot, +8=flags, +20=name
                        const int port = static_cast<int>(rd_in_u32(0));
                        const uint32_t flags = rd_in_u32(8);
                        const std::string name = rd_in_str(20, 1023);
                        const auto root = ensure_mc_root(port);
                        std::filesystem::path full;
                        if (!resolve_contained_path(root, mc_cwd[port & 1], name, full, false)) {
                            wr_ret_i32(-4); // sceMcResDeniedPermit / invalid path
                            break;
                        }

                        // Flag 0x0040 = SCE_CREAT_DIR (sceMcMkdir calls sceMcOpen with 0x40!)
                        if (flags & 0x0040u) {
                            std::error_code ec;
                            if (std::filesystem::exists(full, ec)) {
                                wr_ret_i32(-4); // sceMcResDeniedPermit / already exists
                            } else {
                                std::filesystem::create_directories(full, ec);
                                wr_ret_i32(ec ? -1 : 0);
                            }
                            break;
                        }

                        int fd = -1;
                        for (size_t i = 0; i < mc_files.size(); ++i) {
                            if (!mc_files[i].used) { fd = static_cast<int>(i); break; }
                        }
                        if (fd < 0) { wr_ret_i32(-7); break; } // sceMcResUpLimitHandle

                        std::error_code ec;
                        if (std::filesystem::is_directory(full, ec)) {
                            wr_ret_i32(-4);
                            break;
                        }
                        const bool create = (flags & 0x0200u) != 0;
                        const bool trunc  = (flags & 0x0400u) != 0;
                        const bool write  = (flags & 0x0002u) != 0 || create;
                        const bool read   = (flags & 0x0001u) != 0 || !write;

                        if (!create && !std::filesystem::exists(full, ec)) {
                            wr_ret_i32(-4); // sceMcResNoEntry
                            break;
                        }
                        if (create) {
                            std::filesystem::create_directories(full.parent_path(), ec);
                            if (trunc || !std::filesystem::exists(full, ec)) {
                                std::ofstream init_f(full, std::ios::binary | std::ios::trunc);
                            }
                        }

                        std::ios::openmode om = std::ios::binary;
                        if (read) om |= std::ios::in;
                        if (write) om |= std::ios::out;

                        McFile& mf = mc_files[static_cast<size_t>(fd)];
                        mf = McFile{};
                        mf.fs.open(full, om);
                        if (!mf.fs.is_open()) {
                            wr_ret_i32(-4);
                            break;
                        }
                        mf.used = true;
                        mf.port = port;
                        mf.flags = flags;
                        mf.path = full;
                        wr_ret_i32(fd);
                        break;
                    }
                    case 0x03: { // MC_RPCCMD_CLOSE: in[0]=fd
                        const uint32_t fd = rd_in_u32(0);
                        if (fd < mc_files.size() && mc_files[fd].used) {
                            if (mc_files[fd].fs.is_open()) {
                                mc_files[fd].fs.flush();
                                mc_files[fd].fs.close();
                            }
                            mc_files[fd] = McFile{};
                            wr_ret_i32(0);
                        } else {
                            wr_ret_i32(-1);
                        }
                        break;
                    }
                    case 0x04: { // MC_RPCCMD_SEEK: in[0]=fd, in[3]=offset, in[4]=origin
                        const uint32_t fd = rd_in_u32(0);
                        const int32_t off = static_cast<int32_t>(rd_in_u32(12));
                        const uint32_t origin = rd_in_u32(16);
                        if (fd >= mc_files.size() || !mc_files[fd].used) { wr_ret_i32(-1); break; }
                        std::ios::seekdir dir = (origin == 1) ? std::ios::cur : ((origin == 2) ? std::ios::end : std::ios::beg);
                        mc_files[fd].fs.clear();
                        mc_files[fd].fs.seekg(off, dir);
                        mc_files[fd].fs.seekp(off, dir);
                        const auto pos = mc_files[fd].fs.tellg();
                        wr_ret_i32(pos >= 0 ? static_cast<int32_t>(pos) : 0);
                        break;
                    }
                    case 0x05: { // MC_RPCCMD_READ: in[0]=fd, in[3]=size, in[6]=ee_buf, in[7]=ee_endparam
                        const uint32_t fd       = rd_in_u32(0);
                        const uint32_t size     = rd_in_u32(12);
                        const uint32_t ee_buf   = rd_in_u32(24);
                        const uint32_t endparam = rd_in_u32(28);
                        if (fd >= mc_files.size() || !mc_files[fd].used || !m.mem || !m.mem->ram()) { wr_ret_i32(-1); break; }
                        int32_t got = 0;
                        if (ee_buf != 0 && size > 0) {
                            const uint32_t dst_pa = ee_buf & EE_RAM_MASK;
                            const uint32_t copy_len = std::min<uint32_t>(size, EE_RAM_SIZE - dst_pa);
                            mc_files[fd].fs.clear();
                            mc_files[fd].fs.read(reinterpret_cast<char*>(m.mem->ram() + dst_pa),
                                                 static_cast<std::streamsize>(copy_len));
                            got = static_cast<int32_t>(mc_files[fd].fs.gcount());
                            if (got > 0) {
                                m.mem->invalidate_code_range(dst_pa, static_cast<uint32_t>(got));
                            }
                        }
                        // Zero size1 & size2 in endparam so mcRead end_func @ 0x3EA6F8 does no extra copy!
                        if (endparam != 0) {
                            m.mem->write32(endparam + 0, 0);
                            m.mem->write32(endparam + 4, 0);
                        }
                        wr_ret_i32(got);
                        break;
                    }
                    case 0x06: { // MC_RPCCMD_WRITE: in[0]=fd, in[3]=aligned_sz, in[5]=origin_sz, in[6]=ee_buf, in+32=inline[16]
                        const uint32_t fd         = rd_in_u32(0);
                        const uint32_t aligned_sz = rd_in_u32(12);
                        const uint32_t origin_sz  = rd_in_u32(20);
                        const uint32_t ee_buf     = rd_in_u32(24);
                        if (fd >= mc_files.size() || !mc_files[fd].used || !m.mem || !m.mem->ram()) { wr_ret_i32(-1); break; }
                        mc_files[fd].fs.clear();
                        uint32_t written = 0;
                        if (origin_sz > 0 && send_buf && ssize >= 32u && origin_sz <= ssize - 32u) {
                            mc_files[fd].fs.write(reinterpret_cast<const char*>(send_buf + 32), static_cast<std::streamsize>(origin_sz));
                            written += origin_sz;
                        }
                        if (aligned_sz > 0 && ee_buf != 0) {
                            const uint32_t src_pa = ee_buf & EE_RAM_MASK;
                            const uint32_t safe_aligned = std::min<uint32_t>(aligned_sz, EE_RAM_SIZE - src_pa);
                            mc_files[fd].fs.write(reinterpret_cast<const char*>(m.mem->ram() + src_pa),
                                                  static_cast<std::streamsize>(safe_aligned));
                            written += safe_aligned;
                        }
                        mc_files[fd].fs.flush();
                        wr_ret_i32(static_cast<int32_t>(written));
                        break;
                    }
                    case 0x07: { // MC_RPCCMD_FLUSH
                        const uint32_t fd = rd_in_u32(0);
                        if (fd < mc_files.size() && mc_files[fd].used) mc_files[fd].fs.flush();
                        wr_ret_i32(0);
                        break;
                    }
                    case 0x0B: { // MC_RPCCMD_CHDIR
                        const int port = static_cast<int>(rd_in_u32(0));
                        const std::string name = rd_in_str(20, 1023);
                        const auto root = ensure_mc_root(port);
                        std::filesystem::path target;
                        std::error_code ec;
                        if (resolve_contained_path(root, mc_cwd[port & 1], name, target, true) &&
                            std::filesystem::is_directory(target, ec)) {
                            const auto canon_root = std::filesystem::weakly_canonical(root, ec);
                            const auto rel = std::filesystem::relative(target, canon_root, ec);
                            mc_cwd[port & 1] = (rel.empty() || rel == ".") ? "/" : ("/" + rel.generic_string());
                            wr_ret_i32(0);
                        } else {
                            wr_ret_i32(-4);
                        }
                        break;
                    }
                    case 0x0C: { // MC_RPCCMD_MKDIR
                        const int port = static_cast<int>(rd_in_u32(0));
                        const std::string name = rd_in_str(20, 1023);
                        std::filesystem::path full;
                        if (!resolve_contained_path(ensure_mc_root(port), mc_cwd[port & 1], name, full, false)) {
                            wr_ret_i32(-4);
                            break;
                        }
                        std::error_code ec;
                        std::filesystem::create_directories(full, ec);
                        wr_ret_i32(ec ? -1 : 0);
                        break;
                    }
                    case 0x0D: { // MC_RPCCMD_GET_DIR: +0=port, +4=slot, +8=flags, +12=maxent, +16=table_va, +20=pattern
                        const int port        = static_cast<int>(rd_in_u32(0));
                        const int32_t maxent  = static_cast<int32_t>(rd_in_u32(12));
                        const uint32_t tbl_va = rd_in_u32(16);
                        const std::string pat = rd_in_str(20, 1023);
                        const auto root = ensure_mc_root(port);

                        // Split pattern into parent dir and filename wildcard
                        std::string p = pat;
                        for (char& c : p) if (c == '\\') c = '/';
                        std::string dir_part, file_pat;
                        const size_t sl = p.rfind('/');
                        if (sl == std::string::npos) {
                            dir_part = "";
                            file_pat = p;
                        } else {
                            dir_part = p.substr(0, sl == 0 ? 1 : sl);
                            file_pat = p.substr(sl + 1);
                        }
                        if (file_pat.empty()) file_pat = "*";

                        std::filesystem::path search_dir;
                        std::error_code ec;
                        if (!resolve_contained_path(root, mc_cwd[port & 1], dir_part, search_dir, true) ||
                            !std::filesystem::is_directory(search_dir, ec)) {
                            wr_ret_i32(-4); // sceMcResNoEntry
                            break;
                        }
                        if (maxent <= 0) {
                            wr_ret_i32(0);
                            break;
                        }
                        const int32_t safe_maxent = std::min<int32_t>(maxent, static_cast<int32_t>(EE_RAM_SIZE / 64u));

                        auto emit_dir_entry = [&](const char* name, uint32_t fsz, uint16_t attr, int32_t& count) {
                            if (count >= safe_maxent) return;
                            // Populate 64-byte sceMcTblGetDir struct:
                            // +0..7: _create, +8..15: _modify, +16: fileSizeByte, +20: attrFile, +32..63: name[32]
                            uint8_t ent[64] = {};
                            wr32_le(ent + 16, fsz);
                            wr16_le(ent + 20, attr);
                            std::strncpy(reinterpret_cast<char*>(ent + 32), name, 31);
                            if (m.mem && tbl_va != 0) {
                                m.mem->write_ram_bulk((tbl_va + static_cast<uint32_t>(count) * 64u) & EE_RAM_MASK, ent, 64);
                            }
                            count++;
                        };

                        // Collect regular directory entries first (skipping macOS dotfiles & symlinks)
                        struct HostEntry { std::string name; bool is_dir; uint32_t size; };
                        std::vector<HostEntry> entries;
                        for (const auto& de : std::filesystem::directory_iterator(search_dir, ec)) {
                            if (de.is_symlink(ec)) continue;
                            const std::string fname = de.path().filename().string();
                            if (fname.empty() || fname[0] == '.') continue;
                            const bool is_dir = de.is_directory(ec);
                            const uint32_t fsz = is_dir ? 2u : static_cast<uint32_t>(de.file_size(ec));
                            entries.push_back({ fname, is_dir, fsz });
                        }

                        // PS2 MCMAN invariant (verified in SLUS_214.26 @ 0x001D9628..0x001D9688):
                        // Emit "." and ".." first when matching file_pat (attr=0x8427), then regular entries
                        // with sceMcFileAttrClosed (0x0080) set on regular files (attr=0x8497).
                        int32_t count = 0;
                        if (wildcard_match(file_pat.c_str(), ".")) {
                            emit_dir_entry(".", static_cast<uint32_t>(entries.size() + 2u), 0x8427u, count);
                        }
                        if (wildcard_match(file_pat.c_str(), "..")) {
                            emit_dir_entry("..", 0u, 0x8427u, count);
                        }
                        for (const auto& he : entries) {
                            if (count >= safe_maxent) break;
                            if (!wildcard_match(file_pat.c_str(), he.name.c_str())) continue;
                            const uint16_t attr = he.is_dir ? 0x8427u : 0x8497u;
                            emit_dir_entry(he.name.c_str(), he.size, attr, count);
                        }
                        wr_ret_i32(count);
                        break;
                    }
                    case 0x0F: { // MC_RPCCMD_DELETE: +0=port, +4=slot, +20=name
                        const int port = static_cast<int>(rd_in_u32(0));
                        const std::string name = rd_in_str(20, 1023);
                        std::filesystem::path full;
                        if (!resolve_contained_path(ensure_mc_root(port), mc_cwd[port & 1], name, full, false)) {
                            wr_ret_i32(-4); // Never delete root_dir or follow symlinks!
                            break;
                        }
                        std::error_code ec;
                        const auto st = std::filesystem::symlink_status(full, ec);
                        if (ec || !std::filesystem::exists(st) || std::filesystem::is_symlink(st)) {
                            wr_ret_i32(-4);
                        } else {
                            std::filesystem::remove_all(full, ec);
                            wr_ret_i32(ec ? -1 : 0);
                        }
                        break;
                    }
                    case 0x10: { // MC_RPCCMD_FORMAT
                        const int port = static_cast<int>(rd_in_u32(4));
                        ensure_mc_root(port);
                        wr_ret_i32(0);
                        break;
                    }
                    default:
                        wr_ret_i32(0);
                        break;
                }
                break;
            }

            // -------------------- SDRDRV / libsdr (0x80000701) --------------------
            case SifSid::SDRDRV: {
                Spu2* spu = m.spu2;
                // Verified in SLUS_214.26 sceSdRemote (0x003F0FA0..0x003F1328):
                //   send_buf[0] (+0) holds a self-pointer (e.g. 0x005E5A00);
                //   all RPC arguments begin at send_buf[1] (+4..+20), return value at out[0] (+0).
                const uint32_t arg0 = rd_in_u32(4);
                const uint32_t arg1 = rd_in_u32(8);
                const uint32_t arg2 = rd_in_u32(12);
                const uint32_t arg3 = rd_in_u32(16);
                const uint32_t arg4 = rd_in_u32(20);
                switch (fno) {
                    case 0x8000: // rSdInit(flag=arg0: 0=SD_INIT_COLD, 1=SD_INIT_HOT)
                        if (spu && arg0 == 0u) spu->reset();
                        wr_ret_i32(0);
                        break;
                    case 0x8010: // rSdSetParam(reg=arg0, val=arg1)
                        if (spu) spu->set_param(static_cast<uint16_t>(arg0), static_cast<uint16_t>(arg1));
                        wr_ret_i32(0);
                        break;
                    case 0x8020: // rSdGetParam(reg=arg0)
                        wr_ret_u32(spu ? spu->get_param(static_cast<uint16_t>(arg0)) : 0u);
                        break;
                    case 0x8030: // rSdSetSwitch(reg=arg0, val=arg1)
                        if (spu) spu->set_switch(static_cast<uint16_t>(arg0), arg1);
                        wr_ret_i32(0);
                        break;
                    case 0x8040: // rSdGetSwitch(reg=arg0)
                        wr_ret_u32(spu ? spu->get_switch(static_cast<uint16_t>(arg0)) : 0u);
                        break;
                    case 0x8050: // rSdSetAddr(reg=arg0, val=arg1)
                        if (spu) spu->set_addr(static_cast<uint16_t>(arg0), arg1);
                        wr_ret_i32(0);
                        break;
                    case 0x8060: // rSdGetAddr(reg=arg0)
                        wr_ret_u32(spu ? spu->get_addr(static_cast<uint16_t>(arg0)) : 0u);
                        break;
                    case 0x8070: // rSdSetCoreAttr(entry=arg0, val=arg1)
                        if (spu) spu->set_core_attr(static_cast<uint16_t>(arg0), static_cast<uint16_t>(arg1));
                        wr_ret_i32(0);
                        break;
                    case 0x8080: { // rSdGetCoreAttr(entry=arg0)
                        uint16_t res = 0;
                        if (spu) {
                            const uint16_t entry = static_cast<uint16_t>(arg0);
                            const uint32_t core_off = (entry & 1u) ? 0x400u : 0x000u;
                            const uint16_t attr = spu->read_reg(0x19Au + core_off);
                            switch (entry & 0xFFFEu) {
                                case 0x0002: res = static_cast<uint16_t>((attr >> 7) & 1u); break;
                                case 0x0004: res = static_cast<uint16_t>((attr >> 6) & 1u); break;
                                case 0x0006: res = static_cast<uint16_t>((attr >> 14) & 1u); break;
                                case 0x0008: res = static_cast<uint16_t>((attr >> 8) & 0x3Fu); break;
                                case 0x000A: res = spu->read_reg(0x7C6u); break;
                                default: break;
                            }
                        }
                        wr_ret_u32(res);
                        break;
                    }
                    case 0x80D0: // SDK 3.0.0 rSdVoiceTrans(ch=arg0, mode=arg1, iop_addr=arg2, spu_addr=arg3, size=arg4)
                    case 0x8090: { // Legacy alias for rSdVoiceTrans
                        const int16_t ch = static_cast<int16_t>(arg0);
                        const uint16_t mode = static_cast<uint16_t>(arg1);
                        const uint32_t iop_addr = arg2;
                        const uint32_t spu_addr = arg3;
                        const uint32_t sz = arg4;
                        if (spu && m.mem && m.mem->iop_ram() && sz > 0) {
                            const uint32_t pa = iop_addr & IOP_RAM_MASK;
                            const uint32_t safe_sz = std::min<uint32_t>(sz, IOP_RAM_SIZE - pa);
                            if ((mode & 1u) == 0u) {
                                spu->voice_trans(ch, mode, m.mem->iop_ram() + pa, spu_addr, safe_sz);
                            } else {
                                spu->read_ram(spu_addr, m.mem->iop_ram() + pa, safe_sz);
                            }
                        }
                        wr_ret_i32(static_cast<int32_t>(sz));
                        break;
                    }
                    case 0x80E0: // SDK 3.0.0 rSdBlockTrans
                    case 0x80A0: // Legacy alias for rSdBlockTrans
                        wr_ret_i32(0);
                        break;
                    case 0x80F0: // SDK 3.0.0 rSdVoiceTransStatus -> 1 (transfer complete)
                    case 0x80B0: // Legacy alias for rSdVoiceTransStatus
                    case 0x8100: // SDK 3.0.0 rSdBlockTransStatus -> 1 (transfer complete)
                    case 0x80C0: // Legacy alias for rSdBlockTransStatus
                        wr_ret_i32(1);
                        break;
                    case 0x8130: // rSdSetEffectAttr
                        wr_ret_i32(0);
                        break;
                    default:
                        wr_ret_i32(0);
                        break;
                }
                break;
            }

            // -------------------- Treyarch LIQUID_F.IRX ("LIQD" = 0x4C495144) --------------------
            case SifSid::LIQUID_F: {
                switch (fno) {
                    case 0x0011: // GetVersion -> 0x0301 (verified from LIQUID_F.IRX .data @ 0x52A8!)
                        wr_ret_u32(0x0301u, 0);
                        wr_ret_u32(0u, 4);
                        break;

                    case 0x0012: { // AllocIopMem(size=in[0])
                        const uint64_t raw_sz = rd_in_u32(0);
                        const uint64_t sz = (raw_sz + 15ULL) & ~15ULL;
                        uint32_t ptr = 0;
                        if (sz <= 0x00130000ULL &&
                            static_cast<uint64_t>(liqd_pool_cursor) + sz <= 0x00130000ULL) {
                            ptr = liqd_pool_cursor;
                            liqd_pool_cursor += static_cast<uint32_t>(sz);
                        }
                        wr_ret_u32(ptr, 0);
                        wr_ret_u32(0u, 4);
                        break;
                    }

                    case 0x0022: { // CreateStreamer(buf_size=in[0], chunk_align=in[4], priority=in[8])
                        int32_t sid_idx = -1;
                        for (size_t i = 0; i < liqd_streamers.size(); ++i) {
                            if (!liqd_streamers[i].used) { sid_idx = static_cast<int32_t>(i); break; }
                        }
                        if (sid_idx >= 0) {
                            LiqdStreamer& st = liqd_streamers[static_cast<size_t>(sid_idx)];
                            st = LiqdStreamer{};
                            st.used = true;
                            st.buf_size = rd_in_u32(0);
                            st.chunk_align = rd_in_u32(4);
                            st.priority = (send_buf && ssize > 8) ? send_buf[8] : 0;
                        }
                        wr_ret_i32(sid_idx, 0);
                        wr_ret_u32(0u, 4);
                        break;
                    }

                    case 0x0025: { // OpenFile: +0=pre_lba, +4=pre_size, +8=name[96], +104=cd_mode, +105=host_mode
                        const uint32_t pre_lba  = rd_in_u32(0);
                        const uint32_t pre_size = rd_in_u32(4);
                        const std::string name  = rd_in_str(8, 96);
                        const uint8_t cd_mode   = (send_buf && ssize > 104) ? send_buf[104] : 1;
                        const uint8_t host_mode = (send_buf && ssize > 105) ? send_buf[105] : 0;

                        int32_t fh = -1;
                        for (size_t i = 0; i < liqd_files.size(); ++i) {
                            if (!liqd_files[i].used) { fh = static_cast<int32_t>(i); break; }
                        }
                        if (fh < 0) { wr_ret_i32(-1, 0); wr_ret_u32(0, 4); break; }

                        LiqdFile& lf = liqd_files[static_cast<size_t>(fh)];
                        lf = LiqdFile{};

                        if (cd_mode == 2 && pre_size > 0) {
                            lf.used = true;
                            lf.is_iso = true;
                            lf.lba = pre_lba;
                            lf.size = pre_size;
                            lf.name = name;
                            wr_ret_i32(fh, 0);
                            wr_ret_u32(lf.size, 4);
                            break;
                        }

                        if (host_mode && !host_dir.empty()) {
                            std::filesystem::path p;
                            std::error_code ec;
                            if (resolve_contained_path(host_dir, "/", name, p, false) &&
                                std::filesystem::is_regular_file(p, ec)) {
                                lf.used = true;
                                lf.is_iso = false;
                                lf.size = static_cast<uint32_t>(std::filesystem::file_size(p, ec));
                                lf.name = name;
                                lf.host_path = p;
                                wr_ret_i32(fh, 0);
                                wr_ret_u32(lf.size, 4);
                                break;
                            }
                        }

                        IsoFileEntry entry{};
                        if (iso_reader.find_file(name, entry) && !entry.is_dir) {
                            lf.used = true;
                            lf.is_iso = true;
                            lf.lba = entry.lba;
                            lf.size = entry.size;
                            lf.name = name;
                            wr_ret_i32(fh, 0);
                            wr_ret_u32(lf.size, 4);
                        } else {
                            wr_ret_i32(-1, 0);
                            wr_ret_u32(0, 4);
                        }
                        break;
                    }

                    case 0x0027: { // GetFileSize(fh=in[0])
                        const uint32_t fh = (send_buf && ssize > 0) ? send_buf[0] : 0xFFu;
                        const uint32_t sz = (fh < liqd_files.size() && liqd_files[fh].used) ? liqd_files[fh].size : 0u;
                        wr_ret_u32(sz, 0);
                        wr_ret_u32(0u, 4);
                        break;
                    }

                    case 0x1026: { // CloseFile(fh=in[0])
                        const uint32_t fh = (send_buf && ssize > 0) ? send_buf[0] : 0xFFu;
                        if (fh < liqd_files.size()) liqd_files[fh] = LiqdFile{};
                        break;
                    }

                    case 0x1023: { // SetStreamerPriority(streamer=in[0], prio=in[4])
                        const uint32_t sid_idx = (send_buf && ssize > 0) ? send_buf[0] : 0xFFu;
                        if (sid_idx < liqd_streamers.size() && liqd_streamers[sid_idx].used) {
                            liqd_streamers[sid_idx].priority = (send_buf && ssize > 4) ? send_buf[4] : 0;
                        }
                        break;
                    }

                    case 0x1028: { // AddReadRequest: verified from SLUS_214.26 @ 0x00354D50!
                        // +0=req_id (low byte = streamer_id), +4=fh, +8=ee_dst, +12=byte_size,
                        // +16=file_offset, +20=user_data, +24=callback_fn, +28=callback_arg, +34=prio
                        const uint32_t req_id       = rd_in_u32(0);
                        const uint32_t streamer_id  = req_id & 0xFFu;
                        const uint32_t fh           = rd_in_u32(4) & 0xFFu;
                        const uint32_t ee_dst       = rd_in_u32(8);
                        const uint32_t byte_size    = rd_in_u32(12);
                        const uint32_t file_offset  = rd_in_u32(16);
                        const uint32_t user_data    = rd_in_u32(20);
                        const uint32_t callback_fn  = rd_in_u32(24);
                        const uint32_t callback_arg = rd_in_u32(28);
                        const uint8_t  prio         = (send_buf && ssize > 34) ? send_buf[34] : 0;

                        if (streamer_id < liqd_streamers.size()) {
                            LiqdStreamer& st = liqd_streamers[streamer_id];
                            st.used = true;
                            int slot = -1;
                            const size_t cap = st.requests.size();
                            for (size_t k = 0; k < cap; ++k) {
                                const size_t idx = (st.alloc_cursor + k) % cap;
                                if (!st.requests[idx].in_use) {
                                    slot = static_cast<int>(idx);
                                    st.alloc_cursor = (idx + 1u) % cap;
                                    break;
                                }
                            }
                            if (slot >= 0) {
                                LiqdRequest& rq = st.requests[static_cast<size_t>(slot)];
                                rq = LiqdRequest{};
                                rq.req_id       = req_id;
                                rq.file_handle  = fh;
                                rq.ee_dst       = ee_dst;
                                rq.callback_fn  = callback_fn;
                                rq.byte_size    = byte_size;
                                rq.file_offset  = file_offset;
                                rq.user_data    = user_data;
                                rq.callback_arg = callback_arg;
                                rq.priority     = prio;
                                rq.in_use       = 1;
                                rq.active       = 1;

                                // Execute read directly into EE RAM (zero-alloc NVMe/SSD pread + JIT code invalidation!)
                                bool ok = true;
                                uint32_t copy_len = 0;
                                if (byte_size > 0 && m.mem && m.mem->ram() && ee_dst != 0) {
                                    const uint32_t dst_pa = ee_dst & EE_RAM_MASK;
                                    copy_len = std::min<uint32_t>(byte_size, EE_RAM_SIZE - dst_pa);
                                    if (copy_len > 0) {
                                        ok = liqd_read_file_bytes(fh, file_offset, copy_len, m.mem->ram() + dst_pa);
                                        m.mem->invalidate_code_range(dst_pa, copy_len);
                                    }
                                }
                                rq.bytes_done = ok ? copy_len : 0u;
                                rq.completed  = 1;
                                rq.err1       = ok ? 0 : 1;
                            } else {
                                log_msg(LogLevel::Warn, "liqd",
                                        "Streamer %u request queue full (%zu/%zu) — dropping req_id=0x%08X",
                                        streamer_id, cap, cap, req_id);
                            }
                        }
                        break;
                    }

                    case 0x1021: { // PollStatus -> returns 17408 bytes (16 streamers * (64B indices + 16*64B structs))
                        const size_t expected = 16u * 1088u;
                        if (reply_out.size() < expected) reply_out.resize(expected, 0);
                        std::memset(reply_out.data(), 0, reply_out.size());

                        for (size_t s = 0; s < 16; ++s) {
                            uint8_t* base = reply_out.data() + s * 1088u;
                            // Fill slot index header with -1 (no pending queue items)
                            for (size_t k = 0; k < 16; ++k) {
                                wr32_le(base + k * 4u, 0xFFFFFFFFu);
                            }
                            LiqdStreamer& st = liqd_streamers[s];
                            const size_t cap = st.requests.size();
                            size_t out_slot = 0;
                            size_t next_cursor = st.poll_cursor;
                            for (size_t scanned = 0; scanned < cap && out_slot < 16u; ++scanned) {
                                const size_t idx = (st.poll_cursor + scanned) % cap;
                                LiqdRequest& rq = st.requests[idx];
                                if (!rq.in_use) continue;
                                uint8_t* dst = base + 64u + out_slot * 64u;
                                ++out_slot;
                                next_cursor = (idx + 1u) % cap;
                                wr32_le(dst + 0,  rq.req_id);
                                wr32_le(dst + 4,  rq.file_handle);
                                wr32_le(dst + 8,  rq.ee_dst);
                                wr32_le(dst + 12, rq.callback_fn);
                                wr32_le(dst + 16, rq.bytes_done);
                                wr32_le(dst + 20, rq.byte_size);
                                wr32_le(dst + 28, rq.bytes_done);
                                wr32_le(dst + 44, rq.user_data);
                                wr32_le(dst + 48, rq.callback_arg);
                                dst[52] = rq.in_use;
                                dst[53] = rq.completed;
                                dst[54] = rq.active;
                                dst[55] = rq.canceled;
                                dst[56] = rq.err1;
                                dst[57] = rq.err2;
                                dst[58] = rq.priority;

                                // Once reported as completed, release slot so callback fires exactly once!
                                if (rq.completed) {
                                    rq = LiqdRequest{};
                                }
                            }
                            if (out_slot > 0) {
                                st.poll_cursor = next_cursor;
                            }
                        }
                        break;
                    }

                    case 0x1029: { // CancelRequest(req_id=in[0])
                        const uint32_t req_id = rd_in_u32(0);
                        const uint32_t sid_idx = req_id & 0xFFu;
                        if (sid_idx < liqd_streamers.size()) {
                            for (auto& rq : liqd_streamers[sid_idx].requests) {
                                if (rq.in_use && rq.req_id == req_id) {
                                    rq.canceled = 1;
                                    rq.completed = 1;
                                    break;
                                }
                            }
                        }
                        break;
                    }

                    case 0x102A: { // CancelStreamer(streamer_id=in[0])
                        const uint32_t sid_idx = rd_in_u32(0);
                        if (sid_idx < liqd_streamers.size()) {
                            for (auto& rq : liqd_streamers[sid_idx].requests) {
                                if (rq.in_use) {
                                    rq.canceled = 1;
                                    rq.completed = 1;
                                }
                            }
                        }
                        break;
                    }

                    case 0x102B: { // SetRequestPriority(req_id=in[0], prio=in[4])
                        const uint32_t req_id = rd_in_u32(0);
                        const uint8_t prio = (send_buf && ssize > 4) ? send_buf[4] : 0;
                        const uint32_t sid_idx = req_id & 0xFFu;
                        if (sid_idx < liqd_streamers.size()) {
                            for (auto& rq : liqd_streamers[sid_idx].requests) {
                                if (rq.in_use && rq.req_id == req_id) { rq.priority = prio; break; }
                            }
                        }
                        break;
                    }

                    case 0x1041: // CancelSpuUpload
                        liqd_spu_upload_active = false;
                        liqd_spu_upload_done = true;
                        break;

                    case 0x1042: { // StartSpuUpload: +4=fh, +8=file_offset, +12=byte_size, +16=spu2_dst_addr
                        const uint32_t fh       = rd_in_u32(4) & 0xFFu;
                        const uint32_t file_off = rd_in_u32(8);
                        const uint32_t size     = rd_in_u32(12);
                        const uint32_t spu_dst  = rd_in_u32(16);
                        const uint32_t safe_size = std::min<uint32_t>(size, SPU2_RAM_SIZE);
                        liqd_spu_upload_active = true;
                        liqd_spu_upload_total = safe_size;
                        if (m.spu2 && safe_size > 0) {
                            uint8_t chunk[32768];
                            uint32_t done = 0;
                            while (done < safe_size) {
                                const uint32_t n = std::min<uint32_t>(static_cast<uint32_t>(sizeof(chunk)), safe_size - done);
                                std::memset(chunk, 0, n);
                                liqd_read_file_bytes(fh, static_cast<uint64_t>(file_off) + done, n, chunk);
                                m.spu2->write_ram(spu_dst + done, chunk, n);
                                done += n;
                            }
                        }
                        liqd_spu_upload_done = true;
                        break;
                    }

                    case 0x0043: // PollSpuUpload -> 1 when finished, 0 in progress, -1 if inactive
                        if (!liqd_spu_upload_active) wr_ret_i32(-1, 0);
                        else wr_ret_i32(liqd_spu_upload_done ? 1 : 0, 0);
                        wr_ret_u32(0u, 4);
                        break;

                    case 0x1044: { // UpdateSpuAndStreams (48-voice batch update + 15 streaming channels!)
                        // Verified from SLUS_214.26 @ 0x00351274..0x003524B8 & LIQUID_F.IRX @ 0x3BBC..0x3F44:
                        // EE passes a single shared 2816-byte (0x0B00) in+out buffer (0x52B700):
                        //   +0..+1439    : EE->IOP request half (preserved verbatim in reply)
                        //   +1440..+2815 : 1376-byte IOP->EE reply half (0x52BCA0 = 0x52B700 + 1440)
                        Spu2* spu = m.spu2;
                        constexpr size_t kInSize  = 1440u; // 0x5A0
                        constexpr size_t kOutSize = 1376u; // 16 + 48*28 + 16
                        constexpr size_t kBufSize = kInSize + kOutSize; // 2816u (0x0B00)
                        if (reply_out.size() < kBufSize) reply_out.resize(kBufSize, 0);
                        std::memset(reply_out.data(), 0, reply_out.size());
                        if (send_buf && ssize > 0) {
                            std::memcpy(reply_out.data(), send_buf, std::min<size_t>(ssize, kInSize));
                        }
                        uint8_t* out = reply_out.data() + kInSize;

                        // 1. Read current SPU2 state BEFORE applying incoming batch updates
                        if (spu) {
                            for (int c = 0; c < 2; ++c) {
                                wr32_le(out + c * 4,     spu->get_switch(static_cast<uint16_t>(0x1600u | c)));
                                wr32_le(out + 8 + c * 4, spu->get_switch(static_cast<uint16_t>(0x1700u | c)));
                            }
                            for (int vi = 0; vi < 48; ++vi) {
                                const uint16_t c = (vi >= 24) ? 1u : 0u;
                                const uint16_t v = (vi >= 24) ? static_cast<uint16_t>(vi - 24) : static_cast<uint16_t>(vi);
                                const uint16_t vc = static_cast<uint16_t>((v << 1) | c);
                                uint8_t* outv = out + 16 + vi * 28;
                                uint32_t nax = spu->get_addr(static_cast<uint16_t>(0x2240u | vc)) & ~15u;
                                if (nax <= 20480u) nax = 0u;
                                wr32_le(outv + 0,  nax);
                                wr32_le(outv + 4,  spu->get_addr(static_cast<uint16_t>(0x2140u | vc)));
                                wr32_le(outv + 8,  spu->get_addr(static_cast<uint16_t>(0x2040u | vc)));
                                wr16_le(outv + 12, spu->get_param(static_cast<uint16_t>(0x0500u | vc)));
                                wr16_le(outv + 14, spu->get_param(static_cast<uint16_t>(0x0200u | vc)));
                                wr16_le(outv + 16, spu->get_param(static_cast<uint16_t>(0x0000u | vc)));
                                wr16_le(outv + 18, spu->get_param(static_cast<uint16_t>(0x0100u | vc)));
                                wr16_le(outv + 20, spu->get_param(static_cast<uint16_t>(0x0600u | vc)));
                                wr16_le(outv + 22, spu->get_param(static_cast<uint16_t>(0x0700u | vc)));
                                wr16_le(outv + 24, spu->get_param(static_cast<uint16_t>(0x0300u | vc)));
                                wr16_le(outv + 26, spu->get_param(static_cast<uint16_t>(0x0400u | vc)));
                            }
                        }

                        // Report current stream states 1..15 at out[1360 + i] (= reply_out[2800 + i])
                        for (size_t i = 1; i < 16; ++i) {
                            out[1360 + i] = static_cast<uint8_t>(liqd_audio_streams[i].state);
                        }

                        // 2. Apply incoming 48 voice dirty-flag updates (in[32 + vi*20])
                        if (spu && send_buf && ssize >= 32 + 48 * 20) {
                            for (int vi = 0; vi < 48; ++vi) {
                                const uint8_t* inv = send_buf + 32 + vi * 20;
                                const uint8_t flags = inv[0];
                                if (flags == 0) continue;
                                const uint16_t c = (vi >= 24) ? 1u : 0u;
                                const uint16_t v = (vi >= 24) ? static_cast<uint16_t>(vi - 24) : static_cast<uint16_t>(vi);
                                const uint16_t vc = static_cast<uint16_t>((v << 1) | c);
                                if (flags & 0x02u) spu->set_param(static_cast<uint16_t>(0x0000u | vc), rd16_le(inv + 4));  // VOLL
                                if (flags & 0x04u) spu->set_param(static_cast<uint16_t>(0x0100u | vc), rd16_le(inv + 6));  // VOLR
                                if (flags & 0x01u) spu->set_param(static_cast<uint16_t>(0x0200u | vc), rd16_le(inv + 2));  // PITCH
                                if (flags & 0x20u) spu->set_param(static_cast<uint16_t>(0x0300u | vc), rd16_le(inv + 8));  // ADSR1
                                if (flags & 0x40u) spu->set_param(static_cast<uint16_t>(0x0400u | vc), rd16_le(inv + 10)); // ADSR2
                                if (flags & 0x08u) spu->set_addr(static_cast<uint16_t>(0x2040u | vc),  rd32_le(inv + 12)); // SSA
                                if (flags & 0x10u) spu->set_addr(static_cast<uint16_t>(0x2140u | vc),  rd32_le(inv + 16)); // LSAX
                            }
                        }

                        // 3. Apply 15 incoming stream commands (in[1020 + k*28], k = 0..14 -> slots 1..15)
                        if (send_buf && ssize >= 1020 + 15 * 28) {
                            for (size_t k = 0; k < 15; ++k) {
                                const uint8_t* ins = send_buf + 1020 + k * 28;
                                const uint8_t action = ins[0];
                                const size_t slot = k + 1;
                                LiqdAudioStream& st = liqd_audio_streams[slot];
                                if (action == 1u) {
                                    const uint8_t sidx = ins[2];
                                    const size_t target = (sidx >= 1 && sidx < 16) ? sidx : slot;
                                    LiqdAudioStream& dst_st = liqd_audio_streams[target];
                                    dst_st = LiqdAudioStream{};
                                    dst_st.state        = 2u; // PRELOAD
                                    dst_st.loop         = ins[1];
                                    dst_st.num_channels = std::clamp<uint8_t>(ins[3], 1, 2);
                                    dst_st.voice_idx    = (ins[4] < 48u) ? ins[4] : 0u;
                                    dst_st.file_handle  = rd32_le(ins + 8) & 0xFFu;
                                    dst_st.file_offset  = rd32_le(ins + 12);
                                    const uint32_t num_samples = rd32_le(ins + 16);
                                    dst_st.total_bytes  = ((num_samples + 27u) / 28u) * 16u;
                                    dst_st.spu_buf[0]   = rd32_le(ins + 20);
                                    dst_st.spu_buf[1]   = (dst_st.num_channels > 1) ? rd32_le(ins + 24) : 0u;
                                } else if (action != 0u) {
                                    st.state = action;
                                }
                            }
                        }

                        // 4. Apply Core 0 & Core 1 switches (ENDX clear, KOFF, KON, VMIXEL, VMIXER)
                        if (spu && send_buf && ssize >= 32) {
                            for (int c = 0; c < 2; ++c) {
                                spu->set_switch(static_cast<uint16_t>(0x1700u | c), 0xFFFFFFFFu); // Clear ENDX
                                spu->set_switch(static_cast<uint16_t>(0x1600u | c), rd32_le(send_buf + 0 + c * 4));  // KOFF
                                spu->set_switch(static_cast<uint16_t>(0x1500u | c), rd32_le(send_buf + 8 + c * 4));  // KON
                                spu->set_switch(static_cast<uint16_t>(0x1900u | c), rd32_le(send_buf + 16 + c * 4)); // VMIXEL
                                spu->set_switch(static_cast<uint16_t>(0x1B00u | c), rd32_le(send_buf + 24 + c * 4)); // VMIXER
                            }
                        }

                        // 5. Tick NSL audio streams AFTER KON resets NAX to SSA so newly started streams
                        //    preload 2->3 and active streams don't prematurely refill half 0 from stale NAX.
                        tick_liqd_audio_streams(spu);
                        break;
                    }

                    default:
                        log_msg(LogLevel::Warn, "liqd", "Unhandled LIQUID_F cmd 0x%X", fno);
                        wr_ret_i32(0);
                        break;
                }
                break;
            }

            default:
                log_msg(LogLevel::Warn, "sif", "Unhandled RPC call to SID=0x%08X fno=0x%X", sid, fno);
                wr_ret_i32(0);
                break;
        }
    }

    // Process an incoming SIF1 command packet from EE.
    // Exact 16-byte PS2 SifCmdHeader_t (verified in SLUS_214.26 @ 0x0040FA14, 0x0040FD5C, 0x004101D8..0x0041088C):
    //   +0: psize[7:0] | dsize[31:8], +4: dest, +8: cid, +12: opt
    void process_sif_cmd_packet(Machine& m, const uint8_t* pkt, size_t len) {
        if (!pkt || len < 16) return;
        const uint32_t hdr0  = rd32_le(pkt + 0);
        const uint32_t psize = hdr0 & 0xFFu;
        const uint32_t dsize = hdr0 >> 8;
        const uint32_t dest  = rd32_le(pkt + 4);
        const uint32_t cid   = rd32_le(pkt + 8);
        const uint32_t opt   = rd32_le(pkt + 12);
        (void)psize; (void)dsize;

        switch (cid) {
            case SIF_CMD_CHANGE_SADDR:
                if (len >= 20) {
                    const uint32_t new_addr = rd32_le(pkt + 16);
                    if (new_addr != 0) ee_sif0_buf = new_addr;
                }
                break;

            case SIF_CMD_SET_SREG: {
                if (len >= 24) {
                    const uint32_t idx = rd32_le(pkt + 16) & 31u;
                    const uint32_t val = rd32_le(pkt + 20);
                    sif_regs[idx] = val;
                }
                break;
            }

            case SIF_CMD_INIT_CMD:
                // Verified from SLUS_214.26:
                //   - sceSifInitCmd (@ 0x0040FA00) sends psize=20, opt=0, pkt+16=ee_sif0_recv_buf
                //   - sceSifInitRpc (@ 0x00410018) sends psize=16, opt=mode, then spins on sreg[0]!=0
                if (opt == 0 && psize >= 20 && len >= 20) {
                    const uint32_t recv_buf = rd32_le(pkt + 16);
                    if (recv_buf != 0) ee_sif0_buf = recv_buf;
                }
                smflg |= SIF_STAT_READY;
                if (ee_sif0_buf != 0) {
                    // Reply with SIF_CMD_SET_SREG (0x80000001): idx=0, val=1 -> unblocks sceSifInitRpc!
                    uint8_t sreg_pkt[32] = {};
                    wr32_le(sreg_pkt + 0,  24u); // psize = 24
                    wr32_le(sreg_pkt + 8,  SIF_CMD_SET_SREG);
                    wr32_le(sreg_pkt + 16, 0u);  // idx = 0
                    wr32_le(sreg_pkt + 20, 1u);  // val = 1
                    send_sif0_packet(m, sreg_pkt, sizeof(sreg_pkt));
                }
                break;

            case SIF_CMD_RESET_CMD:
                log_msg(LogLevel::Info, "sif", "IOP Reset requested via SIF_CMD_RESET_CMD — keeping HLE IOP ready");
                smflg = SIF_STAT_READY;
                break;

            case SIF_CMD_RPC_BIND: {
                // Verified from SLUS_214.26 @ 0x00410574:
                //   +16 rec_id, +20 paddr, +24 pid, +28 pkt_addr (SifRpcClientData*), +32 sid
                if (len < 36) break;
                const uint32_t rec_id   = rd32_le(pkt + 16);
                const uint32_t paddr    = rd32_le(pkt + 20);
                const uint32_t pid      = rd32_le(pkt + 24);
                const uint32_t pkt_addr = rd32_le(pkt + 28);
                const uint32_t sid      = rd32_le(pkt + 32);

                // Find or register HLE server handle & dedicated 32 KiB IOP send buffer
                BoundRpcServer* srv = nullptr;
                for (auto& b : bound_servers) {
                    if (b.sid == sid) { srv = &b; break; }
                }
                if (!srv) {
                    const uint32_t slot = static_cast<uint32_t>(bound_servers.size());
                    BoundRpcServer nb{};
                    nb.sid           = sid;
                    nb.server_handle = 0x00100000u + slot * 0x100u;
                    nb.iop_buff      = 0x00140000u + (slot & 15u) * 0x8000u;
                    nb.iop_cbuff     = 0x00110000u + slot * 0x100u;
                    bound_servers.push_back(nb);
                    srv = &bound_servers.back();
                    log_msg(LogLevel::Info, "sif", "Bound RPC SID=0x%08X -> server=0x%08X buff=0x%08X",
                            sid, srv->server_handle, srv->iop_buff);
                }

                // Reply with SifRpcRendPkt_t (verified from SLUS_214.26 @ 0x004101F8..0x00410268):
                //   +0 psize=64, +8 cid=0x80000008, +16 rec_id, +20 paddr, +24 pid, +28 pkt_addr,
                //   +32 orig_cid, +36 server, +40 buff, +44 cbuff
                uint8_t rend[64] = {};
                wr32_le(rend + 0,  64u);
                wr32_le(rend + 8,  SIF_CMD_RPC_END);
                wr32_le(rend + 16, rec_id);
                wr32_le(rend + 20, paddr);
                wr32_le(rend + 24, pid);
                wr32_le(rend + 28, pkt_addr);
                wr32_le(rend + 32, SIF_CMD_RPC_BIND);
                wr32_le(rend + 36, srv->server_handle);
                wr32_le(rend + 40, srv->iop_buff);
                wr32_le(rend + 44, srv->iop_cbuff);
                send_sif0_packet(m, rend, sizeof(rend));
                break;
            }

            case SIF_CMD_RPC_CALL: {
                // Verified from SLUS_214.26 @ 0x00410788..0x0041088C:
                //   +4 dest(iop_buff), +16 rec_id, +20 paddr, +24 pid, +28 pkt_addr,
                //   +32 fno, +36 ssize, +40 recv_ee, +44 rsize, +48 rmode, +52 server
                if (len < 56) break;
                const uint32_t rec_id   = rd32_le(pkt + 16);
                const uint32_t paddr    = rd32_le(pkt + 20);
                const uint32_t pid      = rd32_le(pkt + 24);
                const uint32_t pkt_addr = rd32_le(pkt + 28);
                const uint32_t fno      = rd32_le(pkt + 32);
                const uint32_t ssize    = rd32_le(pkt + 36);
                const uint32_t recv_ee  = rd32_le(pkt + 40);
                const uint32_t rsize    = rd32_le(pkt + 44);
                const uint32_t server   = rd32_le(pkt + 52);

                uint32_t sid = 0;
                uint32_t iop_buff = dest;
                for (const auto& b : bound_servers) {
                    if (b.server_handle == server) {
                        sid = b.sid;
                        if (iop_buff == 0) iop_buff = b.iop_buff;
                        break;
                    }
                }

                const uint8_t* send_ptr = nullptr;
                uint32_t safe_ssize = ssize;
                if (m.mem && m.mem->iop_ram() && ssize > 0) {
                    const uint32_t pa = iop_buff & IOP_RAM_MASK;
                    send_ptr = m.mem->iop_ram() + pa;
                    safe_ssize = std::min<uint32_t>(ssize, IOP_RAM_SIZE - pa);
                }

                dispatch_rpc(m, sid, fno, send_ptr, safe_ssize, rpc_reply_scratch, rsize);

                if (m.mem && recv_ee != 0 && rsize > 0 && !rpc_reply_scratch.empty()) {
                    const size_t copy_len = std::min<size_t>(rsize, rpc_reply_scratch.size());
                    m.mem->write_ram_bulk(recv_ee & EE_RAM_MASK, rpc_reply_scratch.data(), copy_len);
                }

                // Reply with SifRpcRendPkt_t (cid = 0x80000008, 64 bytes)
                uint8_t rend[64] = {};
                wr32_le(rend + 0,  64u);
                wr32_le(rend + 8,  SIF_CMD_RPC_END);
                wr32_le(rend + 16, rec_id);
                wr32_le(rend + 20, paddr);
                wr32_le(rend + 24, pid);
                wr32_le(rend + 28, pkt_addr);
                wr32_le(rend + 32, SIF_CMD_RPC_CALL);
                wr32_le(rend + 36, server);
                send_sif0_packet(m, rend, sizeof(rend));
                break;
            }

            case SIF_CMD_RPC_RDATA: {
                // Verified from SLUS_214.26 @ 0x0041032C..0x0041037C:
                //   +16 rec_id, +20 paddr, +24 pid, +28 pkt_addr, +32 src_iop, +36 dst_ee, +40 size
                if (len < 44) break;
                const uint32_t rec_id   = rd32_le(pkt + 16);
                const uint32_t paddr    = rd32_le(pkt + 20);
                const uint32_t pid      = rd32_le(pkt + 24);
                const uint32_t pkt_addr = rd32_le(pkt + 28);
                const uint32_t src_iop  = rd32_le(pkt + 32);
                const uint32_t dst_ee   = rd32_le(pkt + 36);
                const uint32_t sz       = rd32_le(pkt + 40);

                if (m.mem && m.mem->iop_ram() && dst_ee != 0 && sz > 0) {
                    const uint32_t pa = src_iop & IOP_RAM_MASK;
                    const uint32_t safe_sz = std::min<uint32_t>(sz, IOP_RAM_SIZE - pa);
                    m.mem->write_ram_bulk(dst_ee & EE_RAM_MASK, m.mem->iop_ram() + pa, safe_sz);
                }

                uint8_t rend[64] = {};
                wr32_le(rend + 0,  64u);
                wr32_le(rend + 8,  SIF_CMD_RPC_END);
                wr32_le(rend + 16, rec_id);
                wr32_le(rend + 20, paddr);
                wr32_le(rend + 24, pid);
                wr32_le(rend + 28, pkt_addr);
                wr32_le(rend + 32, SIF_CMD_RPC_RDATA);
                send_sif0_packet(m, rend, sizeof(rend));
                break;
            }

            default:
                break;
        }
    }
};

IopSif::IopSif(Machine& m) : machine_(m), impl_(std::make_unique<Impl>()) {
    reset();
}

IopSif::~IopSif() = default;

void IopSif::reset() {
    impl_->reset();
}

bool IopSif::open_iso(const std::string& iso_path) {
    return impl_->iso_reader.open(iso_path);
}

void IopSif::set_memcard_dir(const std::string& mc0_dir, const std::string& mc1_dir) {
    if (!mc0_dir.empty()) impl_->mc_dir[0] = mc0_dir;
    if (!mc1_dir.empty()) impl_->mc_dir[1] = mc1_dir;
}

void IopSif::set_host_dir(const std::string& host_dir) {
    impl_->host_dir = host_dir;
}

void IopSif::set_input_provider(InputProviderFn fn) {
    impl_->input_provider = std::move(fn);
}

Iso9660Reader& IopSif::iso() { return impl_->iso_reader; }
const Iso9660Reader& IopSif::iso() const { return impl_->iso_reader; }

uint32_t IopSif::read_sif_reg(uint32_t addr) {
    switch (addr & 0xFFu) {
        case 0x00: return impl_->mscom;
        case 0x10: return impl_->smcom;
        case 0x20: return impl_->msflg;
        case 0x30: return impl_->smflg | SIF_STAT_READY;
        case 0x40: return impl_->ctrl;
        case 0x60: return impl_->bd6;
        default:   return 0;
    }
}

void IopSif::write_sif_reg(uint32_t addr, uint32_t val) {
    switch (addr & 0xFFu) {
        case 0x00: impl_->mscom = val; break;
        case 0x10: impl_->smcom = val; break;
        case 0x20: impl_->msflg |= val; break;
        case 0x30: impl_->smflg &= ~val; impl_->smflg |= SIF_STAT_READY; break;
        case 0x40: impl_->ctrl = val; break;
        case 0x60: impl_->bd6 = val; break;
        default:   break;
    }
}

uint32_t IopSif::sif_get_reg(uint32_t reg_idx) const {
    // Bit 31 (0x80000000) selects software SIF system registers 0..31;
    // Lower IDs 1..4 are PS2 hardware SIF registers (verified in SLUS_214.26 @ 0x0040F9A0):
    //   1 = SIF_REG_MAINADDR (mscom), 2 = SIF_REG_SUBADDR (iop_sif1_buf),
    //   3 = SIF_REG_MSFLAG, 4 = SIF_REG_SMFLAG (SIF_STAT_BOOTEND | CMDINIT | SIFINIT)
    if (reg_idx & 0x80000000u) {
        return impl_->sif_regs[reg_idx & 31u];
    }
    switch (reg_idx) {
        case 1:  return impl_->mscom;
        case 2:  return impl_->iop_sif1_buf;
        case 3:  return impl_->msflg;
        case 4:  return impl_->smflg | SIF_STAT_READY;
        default: return impl_->sif_regs[reg_idx & 31u];
    }
}

void IopSif::sif_set_reg(uint32_t reg_idx, uint32_t val) {
    if (reg_idx & 0x80000000u) {
        const uint32_t idx = reg_idx & 31u;
        impl_->sif_regs[idx] = val;
        if (idx == 0 && val != 0 && impl_->iop_sif1_buf == 0) impl_->iop_sif1_buf = val;
        return;
    }
    switch (reg_idx) {
        case 1:  impl_->mscom = val; break;
        case 2:  if (val != 0) impl_->iop_sif1_buf = val; break;
        case 3:  impl_->msflg = val; break;
        case 4:  impl_->smflg = val | SIF_STAT_READY; break;
        default: impl_->sif_regs[reg_idx & 31u] = val; break;
    }
}

int32_t IopSif::sif_set_dma(uint32_t ee_src, uint32_t iop_dst, uint32_t size, uint32_t attr) {
    if (!machine_.mem || !machine_.mem->iop_ram() || size == 0) {
        return impl_->next_dma_id++;
    }
    const uint32_t dst_pa = iop_dst & IOP_RAM_MASK;
    const uint32_t safe_sz = std::min<uint32_t>(size, IOP_RAM_SIZE - dst_pa);
    machine_.mem->read_ram_bulk(ee_src & EE_RAM_MASK, machine_.mem->iop_ram() + dst_pa, safe_sz);

    // Check if this transfer delivers a SIF command packet (exact cid at offset +8!)
    const uint8_t* pkt = machine_.mem->iop_ram() + dst_pa;
    const bool is_cmd_dst = (dst_pa == (impl_->iop_sif1_buf & IOP_RAM_MASK)) || ((attr & 0x04u) != 0);
    if (is_cmd_dst && safe_sz >= 16) {
        const uint32_t cid = rd32_le(pkt + 8);
        if (cid >= 0x80000000u) {
            impl_->process_sif_cmd_packet(machine_, pkt, safe_sz);
        }
    }
    return impl_->next_dma_id++;
}

int32_t IopSif::sif_set_dma_list(uint32_t transfer_list_va, int32_t count) {
    if (!machine_.mem || count <= 0) return 0;
    int32_t last_id = 0;
    for (int32_t i = 0; i < count; ++i) {
        const uint32_t entry_va = transfer_list_va + static_cast<uint32_t>(i) * 16u;
        const uint32_t src  = machine_.mem->read32(entry_va + 0);
        const uint32_t dst  = machine_.mem->read32(entry_va + 4);
        const uint32_t size = machine_.mem->read32(entry_va + 8);
        const uint32_t attr = machine_.mem->read32(entry_va + 12);
        last_id = sif_set_dma(src, dst, size, attr);
    }
    return last_id;
}

int32_t IopSif::sif_dma_stat(int32_t id) {
    (void)id;
    // Negative means DMA transfer already completed in PS2 SDK SifDmaStat!
    return -1;
}

void IopSif::on_sif1_dma(const uint8_t* data, size_t bytes) {
    if (!data || bytes < 16) return;
    // Handle both raw SIF command packets (cid at +8) and TTE=1 prefixed packets ([u32 iop_addr, u32 len] + payload)
    if (rd32_le(data + 8) >= 0x80000000u) {
        impl_->process_sif_cmd_packet(machine_, data, bytes);
        return;
    }
    if (bytes >= 24 && machine_.mem && machine_.mem->iop_ram()) {
        const uint32_t iop_addr = rd32_le(data + 0) & IOP_RAM_MASK;
        const size_t payload_len = bytes - 8u;
        const size_t safe_len = std::min<size_t>(payload_len, IOP_RAM_SIZE - iop_addr);
        std::memcpy(machine_.mem->iop_ram() + iop_addr, data + 8, safe_len);
        if (safe_len >= 16 && rd32_le(data + 8 + 8) >= 0x80000000u) {
            impl_->process_sif_cmd_packet(machine_, data + 8, safe_len);
        }
    }
}

size_t IopSif::pull_sif0_dma(uint8_t* dst, size_t max_bytes) {
    if (!dst || max_bytes == 0 || impl_->sif0_fifo.empty()) return 0;
    const size_t n = std::min(max_bytes, impl_->sif0_fifo.size());
    for (size_t i = 0; i < n; ++i) {
        dst[i] = impl_->sif0_fifo.front();
        impl_->sif0_fifo.pop_front();
    }
    return n;
}

bool IopSif::has_sif0_data() const {
    return !impl_->sif0_fifo.empty();
}

void IopSif::tick(uint64_t ee_cycles) {
    (void)ee_cycles;
    impl_->tick_liqd_audio_streams(machine_.spu2);
}

void IopSif::on_vblank() {
    impl_->write_pad_dma_buf(machine_, 0);
    impl_->write_pad_dma_buf(machine_, 1);
    impl_->tick_liqd_audio_streams(machine_.spu2);
}

void IopSif::refresh_pads() {
    impl_->write_pad_dma_buf(machine_, 0);
    impl_->write_pad_dma_buf(machine_, 1);
}

void IopSif::save_state(StateWriter& w) const {
    static_assert(std::is_trivially_copyable_v<BoundRpcServer>, "BoundRpcServer must be trivially copyable");
    static_assert(std::is_trivially_copyable_v<PadPort>, "PadPort must be trivially copyable");
    static_assert(std::is_trivially_copyable_v<LiqdRequest>, "LiqdRequest must be trivially copyable");
    static_assert(std::is_trivially_copyable_v<LiqdAudioStream>, "LiqdAudioStream must be trivially copyable");

    constexpr uint32_t kIopStateVer = 1u;
    w.write_u32(kIopStateVer);

    // Virtual MC working directories only (never serialize host absolute paths or callbacks!)
    w.write_string(impl_->mc_cwd[0]);
    w.write_string(impl_->mc_cwd[1]);

    // SBUS / SIF registers & DMA ID
    w.write_u32(impl_->mscom);
    w.write_u32(impl_->smcom);
    w.write_u32(impl_->msflg);
    w.write_u32(impl_->smflg);
    w.write_u32(impl_->ctrl);
    w.write_u32(impl_->bd6);
    w.write_bytes(impl_->sif_regs.data(), impl_->sif_regs.size() * sizeof(uint32_t));
    w.write_u32(impl_->ee_sif0_buf);
    w.write_u32(impl_->iop_sif1_buf);
    w.write_i32(impl_->next_dma_id);

    // SIF0 outgoing FIFO
    w.write_u32(static_cast<uint32_t>(impl_->sif0_fifo.size()));
    for (uint8_t b : impl_->sif0_fifo) w.write_u8(b);

    // Bound RPC servers & IOP heap cursors
    w.write_u32(static_cast<uint32_t>(impl_->bound_servers.size()));
    for (const auto& bs : impl_->bound_servers) w.write_pod(bs);
    w.write_u32(impl_->iop_heap_cursor);
    w.write_u32(impl_->liqd_pool_cursor);

    // Loaded modules (sorted by key for 100% deterministic snapshots)
    std::vector<std::pair<std::string, int32_t>> mods(impl_->loaded_modules.begin(), impl_->loaded_modules.end());
    std::sort(mods.begin(), mods.end(), [](const auto& a, const auto& b) { return a.first < b.first; });
    w.write_u32(static_cast<uint32_t>(mods.size()));
    for (const auto& [k, mid] : mods) {
        w.write_string(k);
        w.write_i32(mid);
    }
    w.write_i32(impl_->next_module_id);

    // CDVD & PADMAN state
    w.write_i32(impl_->cd_error);
    w.write_u32(impl_->cd_st_lba);
    w.write_u32(impl_->cd_st_active);
    w.write_pod(impl_->pads[0]);
    w.write_pod(impl_->pads[1]);

    // FILEIO virtual ISO/ROMVER descriptors (omit host filesystem handles & paths)
    uint32_t fio_count = 0;
    for (const auto& f : impl_->fio_files) {
        if (f.used && (f.is_romver || f.is_iso)) ++fio_count;
    }
    w.write_u32(fio_count);
    for (uint32_t i = 0; i < impl_->fio_files.size(); ++i) {
        const auto& f = impl_->fio_files[i];
        if (!f.used || (!f.is_romver && !f.is_iso)) continue;
        w.write_u32(i);
        w.write_bool(f.is_romver);
        w.write_bool(f.is_iso);
        w.write_u32(f.iso_lba);
        w.write_u32(f.iso_size);
        w.write_i64(f.pos);
    }

    // LIQUID_F open files (PS2 virtual disc/host name only — never absolute host_path)
    uint32_t liqd_file_count = 0;
    for (const auto& lf : impl_->liqd_files) {
        if (lf.used) ++liqd_file_count;
    }
    w.write_u32(liqd_file_count);
    for (uint32_t i = 0; i < impl_->liqd_files.size(); ++i) {
        const auto& lf = impl_->liqd_files[i];
        if (!lf.used) continue;
        w.write_u32(i);
        w.write_bool(lf.is_iso);
        w.write_u32(lf.lba);
        w.write_u32(lf.size);
        w.write_string(lf.name);
    }

    // LIQUID_F streamers (16 streamers x up to 128 in-use requests)
    uint32_t streamer_count = 0;
    for (const auto& st : impl_->liqd_streamers) {
        if (st.used) ++streamer_count;
    }
    w.write_u32(streamer_count);
    for (uint32_t s = 0; s < impl_->liqd_streamers.size(); ++s) {
        const auto& st = impl_->liqd_streamers[s];
        if (!st.used) continue;
        w.write_u32(s);
        w.write_u32(st.buf_size);
        w.write_u32(st.chunk_align);
        w.write_u8(st.priority);
        w.write_u32(static_cast<uint32_t>(st.alloc_cursor));
        w.write_u32(static_cast<uint32_t>(st.poll_cursor));
        uint32_t rq_count = 0;
        for (const auto& rq : st.requests) {
            if (rq.in_use) ++rq_count;
        }
        w.write_u32(rq_count);
        for (uint32_t k = 0; k < st.requests.size(); ++k) {
            if (!st.requests[k].in_use) continue;
            w.write_u32(k);
            w.write_pod(st.requests[k]);
        }
    }

    // LIQUID_F NSL audio streams (16 slots) & SPU upload status
    for (const auto& as : impl_->liqd_audio_streams) w.write_pod(as);
    w.write_bool(impl_->liqd_spu_upload_active);
    w.write_bool(impl_->liqd_spu_upload_done);
    w.write_u32(impl_->liqd_spu_upload_total);
}

bool IopSif::load_state(StateReader& r) {
    constexpr uint32_t kIopStateVer       = 1u;
    constexpr uint32_t kMaxSif0FifoBytes  = 4u * 1024u * 1024u;
    constexpr uint32_t kMaxBoundServers   = 256u;
    constexpr uint32_t kMaxLoadedModules  = 2048u;

    const uint32_t ver = r.read_u32();
    if (!r.ok() || ver != kIopStateVer) return false;

    // Parse transactionally into local temporaries so truncated/corrupt input leaves live state untouched
    std::string mc_cwd0, mc_cwd1;
    if (!r.read_string(mc_cwd0, 1024u) || !r.read_string(mc_cwd1, 1024u)) return false;

    const uint32_t mscom = r.read_u32();
    const uint32_t smcom = r.read_u32();
    const uint32_t msflg = r.read_u32();
    const uint32_t smflg = r.read_u32();
    const uint32_t ctrl  = r.read_u32();
    const uint32_t bd6   = r.read_u32();
    std::array<uint32_t, 32> sif_regs{};
    if (!r.read_bytes(sif_regs.data(), sif_regs.size() * sizeof(uint32_t))) return false;
    const uint32_t ee_sif0_buf  = r.read_u32();
    const uint32_t iop_sif1_buf = r.read_u32();
    const int32_t  next_dma_id  = r.read_i32();

    const uint32_t fifo_len = r.read_u32();
    if (!r.ok() || fifo_len > kMaxSif0FifoBytes || fifo_len > r.remaining()) return false;
    std::deque<uint8_t> sif0_fifo;
    for (uint32_t i = 0; i < fifo_len; ++i) {
        sif0_fifo.push_back(r.read_u8());
    }

    const uint32_t srv_count = r.read_u32();
    if (!r.ok() || srv_count > kMaxBoundServers) return false;
    std::vector<BoundRpcServer> bound_servers(srv_count);
    for (uint32_t i = 0; i < srv_count; ++i) {
        if (!r.read_pod(bound_servers[i])) return false;
    }
    const uint32_t iop_heap_cursor  = r.read_u32();
    const uint32_t liqd_pool_cursor = r.read_u32();

    const uint32_t mod_count = r.read_u32();
    if (!r.ok() || mod_count > kMaxLoadedModules) return false;
    std::unordered_map<std::string, int32_t> loaded_modules;
    for (uint32_t i = 0; i < mod_count; ++i) {
        std::string key;
        if (!r.read_string(key, 512u)) return false;
        const int32_t mid = r.read_i32();
        if (!r.ok()) return false;
        loaded_modules[std::move(key)] = mid;
    }
    const int32_t next_module_id = r.read_i32();

    const int32_t  cd_error     = r.read_i32();
    const uint32_t cd_st_lba    = r.read_u32();
    const uint32_t cd_st_active = r.read_u32();
    PadPort pads[2]{};
    if (!r.read_pod(pads[0]) || !r.read_pod(pads[1])) return false;

    const uint32_t fio_count = r.read_u32();
    if (!r.ok() || fio_count > impl_->fio_files.size()) return false;
    struct SavedFio { uint32_t idx; bool is_romver; bool is_iso; uint32_t lba; uint32_t size; int64_t pos; };
    std::vector<SavedFio> saved_fio(fio_count);
    for (uint32_t k = 0; k < fio_count; ++k) {
        auto& sf = saved_fio[k];
        sf.idx       = r.read_u32();
        sf.is_romver = r.read_bool();
        sf.is_iso    = r.read_bool();
        sf.lba       = r.read_u32();
        sf.size      = r.read_u32();
        sf.pos       = r.read_i64();
        if (!r.ok() || sf.idx >= impl_->fio_files.size() || sf.pos < 0) return false;
    }

    const uint32_t liqd_file_count = r.read_u32();
    if (!r.ok() || liqd_file_count > impl_->liqd_files.size()) return false;
    std::array<LiqdFile, 64> liqd_files{};
    for (uint32_t k = 0; k < liqd_file_count; ++k) {
        const uint32_t idx = r.read_u32();
        if (!r.ok() || idx >= liqd_files.size()) return false;
        LiqdFile& lf = liqd_files[idx];
        lf.used   = true;
        lf.is_iso = r.read_bool();
        lf.lba    = r.read_u32();
        lf.size   = r.read_u32();
        if (!r.read_string(lf.name, 512u)) return false;
        if (!lf.is_iso && !impl_->host_dir.empty()) {
            std::filesystem::path resolved;
            if (resolve_contained_path(impl_->host_dir, "/", lf.name, resolved, false)) {
                lf.host_path = std::move(resolved);
            }
        }
    }

    const uint32_t streamer_count = r.read_u32();
    if (!r.ok() || streamer_count > impl_->liqd_streamers.size()) return false;
    std::array<LiqdStreamer, 16> liqd_streamers{};
    for (uint32_t k = 0; k < streamer_count; ++k) {
        const uint32_t s = r.read_u32();
        if (!r.ok() || s >= liqd_streamers.size()) return false;
        LiqdStreamer& st = liqd_streamers[s];
        st.used        = true;
        st.buf_size    = r.read_u32();
        st.chunk_align = r.read_u32();
        st.priority    = r.read_u8();
        const uint32_t ac = r.read_u32();
        const uint32_t pc = r.read_u32();
        const uint32_t rq_count = r.read_u32();
        if (!r.ok() || ac >= st.requests.size() || pc >= st.requests.size() || rq_count > st.requests.size()) {
            return false;
        }
        st.alloc_cursor = ac;
        st.poll_cursor  = pc;
        for (uint32_t j = 0; j < rq_count; ++j) {
            const uint32_t ridx = r.read_u32();
            if (!r.ok() || ridx >= st.requests.size()) return false;
            if (!r.read_pod(st.requests[ridx])) return false;
        }
    }

    std::array<LiqdAudioStream, 16> liqd_audio_streams{};
    for (auto& as : liqd_audio_streams) {
        if (!r.read_pod(as)) return false;
        if (as.voice_idx >= 48u) as.voice_idx = 0u;
        if (as.num_channels > 2u) as.num_channels = 2u;
    }
    const bool     liqd_spu_upload_active = r.read_bool();
    const bool     liqd_spu_upload_done   = r.read_bool();
    const uint32_t liqd_spu_upload_total  = r.read_u32();
    if (!r.ok()) return false;

    // Commit restored state while keeping host iso_reader, input_provider, mc_dir & host_dir intact!
    for (auto& f : impl_->fio_files) {
        if (f.host_fs.is_open()) f.host_fs.close();
        f = FioFile{};
    }
    for (const auto& sf : saved_fio) {
        FioFile& f = impl_->fio_files[sf.idx];
        f.used      = true;
        f.is_romver = sf.is_romver;
        f.is_iso    = sf.is_iso;
        f.iso_lba   = sf.lba;
        f.iso_size  = sf.size;
        f.pos       = sf.pos;
    }
    for (auto& f : impl_->mc_files) {
        if (f.fs.is_open()) f.fs.close();
        f = McFile{};
    }

    impl_->mc_cwd[0]             = std::move(mc_cwd0);
    impl_->mc_cwd[1]             = std::move(mc_cwd1);
    impl_->mscom                 = mscom;
    impl_->smcom                 = smcom;
    impl_->msflg                 = msflg;
    impl_->smflg                 = smflg | SIF_STAT_READY;
    impl_->ctrl                  = ctrl;
    impl_->bd6                   = bd6;
    impl_->sif_regs              = sif_regs;
    impl_->ee_sif0_buf           = ee_sif0_buf;
    impl_->iop_sif1_buf          = iop_sif1_buf;
    impl_->next_dma_id           = next_dma_id;
    impl_->sif0_fifo             = std::move(sif0_fifo);
    impl_->bound_servers         = std::move(bound_servers);
    impl_->iop_heap_cursor       = iop_heap_cursor;
    impl_->liqd_pool_cursor      = liqd_pool_cursor;
    impl_->loaded_modules        = std::move(loaded_modules);
    impl_->next_module_id        = next_module_id;
    impl_->cd_error              = cd_error;
    impl_->cd_st_lba             = cd_st_lba;
    impl_->cd_st_active          = cd_st_active;
    impl_->pads[0]               = pads[0];
    impl_->pads[1]               = pads[1];
    impl_->liqd_files            = std::move(liqd_files);
    impl_->liqd_streamers        = std::move(liqd_streamers);
    impl_->liqd_audio_streams    = std::move(liqd_audio_streams);
    impl_->liqd_spu_upload_active = liqd_spu_upload_active;
    impl_->liqd_spu_upload_done   = liqd_spu_upload_done;
    impl_->liqd_spu_upload_total  = liqd_spu_upload_total;
    impl_->rpc_reply_scratch.clear();
    return true;
}

} // namespace cod3
