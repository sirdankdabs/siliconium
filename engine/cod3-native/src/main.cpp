#include "cod3/cod3_patches.hpp"
#include "cod3/controls.hpp"
#include "cod3/dmac_vif_gif.hpp"
#include "cod3/ee_cpu.hpp"
#include "cod3/gs.hpp"
#include "cod3/kernel_iop.hpp"
#include "cod3/memory.hpp"
#include "cod3/metal_renderer.hpp"
#include "cod3/mtgs.hpp"
#include "cod3/mtvu.hpp"
#include "cod3/platform.hpp"
#include "cod3/savestate.hpp"
#include "cod3/types.hpp"
#include "cod3/vu.hpp"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <csignal>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <locale>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

namespace cod3 {
namespace {

std::atomic<bool> g_signal_quit{false};

void handle_term_signal(int) noexcept {
    g_signal_quit.store(true, std::memory_order_relaxed);
}

bool parse_double_c(const std::string& s, double& out) {
    std::istringstream iss(s);
    iss.imbue(std::locale::classic());
    double v = 0.0;
    iss >> v;
    if (!iss || !std::isfinite(v)) return false;
    out = v;
    return true;
}

float parse_float_c(const std::string& s, float fallback) {
    double v = 0.0;
    return parse_double_c(s, v) ? static_cast<float>(v) : fallback;
}

std::string parse_boot2_elf_from_system_cnf(const std::vector<uint8_t>& cnf) {
    const std::string text(reinterpret_cast<const char*>(cnf.data()), cnf.size());
    std::istringstream iss(text);
    std::string line;
    while (std::getline(iss, line)) {
        // Strip CR and leading spaces
        while (!line.empty() && (line.back() == '\r' || line.back() == ' ' || line.back() == '\t')) {
            line.pop_back();
        }
        size_t pos = line.find("BOOT2");
        if (pos == std::string::npos) continue;
        size_t eq = line.find('=', pos);
        if (eq == std::string::npos) continue;
        std::string val = line.substr(eq + 1);
        size_t start = val.find_first_not_of(" \t");
        if (start == std::string::npos) continue;
        val = val.substr(start);
        // Strip cdrom0:\ or cdrom0:/ prefix (case-insensitive)
        std::string up = val;
        for (char& c : up) c = static_cast<char>(std::toupper(static_cast<unsigned char>(c)));
        if (up.rfind("CDROM0:", 0) == 0) {
            val = val.substr(7);
        }
        while (!val.empty() && (val.front() == '\\' || val.front() == '/')) {
            val.erase(val.begin());
        }
        size_t semi = val.find(';');
        if (semi != std::string::npos) {
            val.resize(semi);
        }
        while (!val.empty() && (val.back() == ' ' || val.back() == '\t')) {
            val.pop_back();
        }
        if (!val.empty()) {
            return val;
        }
    }
    return {};
}

struct ScriptedInputEvent {
    uint64_t start_vblank = 0;
    uint64_t end_vblank   = 0;
    uint16_t buttons      = 0;
    uint8_t  lx           = 128;
    uint8_t  ly           = 128;
    uint8_t  rx           = 128;
    uint8_t  ry           = 128;
};

struct CliOptions {
    std::string iso_path;
    std::string elf_path;
    std::string mc_dir         = ".build/cod3-mc0";
    std::string state_dir;
    std::string controls_file;
    std::string cache_dir      = ".build/cod3-metal-cache";
    std::string capture_png;
    std::string capture_dir;
    uint64_t    capture_every  = 0;
    uint64_t    bench_from_vb  = 0;
    uint64_t    max_vblanks    = 0;
    uint64_t    max_gs_frames  = 0;
    double      max_seconds    = 0.0;
    int         scale          = 2;
    uint32_t    output_width   = 0;
    uint32_t    output_height  = 0;
    int         load_slot      = 0;
    float       aspect_ratio   = 16.0f / 9.0f;
    float       fov_deg        = kDefaultFovDeg;
    bool        fov_cli_set    = false;
    float       mouse_sens     = 1.0f;
    float       deadzone       = 0.12f;
    int         target_hz      = 160;
    int         anisotropy     = 8;
    bool        headless       = true; // Default headless for safety
    bool        fullscreen     = false;
    bool        invert_y       = false;
    bool        direct_mouse   = true;
    bool        rumble         = true;
    bool        sharpen        = false;
    bool        enable_metalfx = false;
    bool        show_stats     = false;
    bool        fill_screen    = false;
    bool        use_ee_jit     = true;
    bool        use_vu_jit     = true;
    bool        use_mtgs       = true;
    bool        use_mtvu       = true;
    bool        enable_audio   = false;
    bool        fps_unlock     = true;
    bool        high_hz_headless = false;
    bool        enable_zero_popin = true;
    bool        skip_movies    = false;
    bool        pace_headless  = false;
    LogLevel    log_level      = LogLevel::Info;
    std::vector<ScriptedInputEvent> input_events;
};

uint32_t crc32_compute(const uint8_t* data, size_t len) noexcept {
    uint32_t crc = 0xFFFFFFFFu;
    for (size_t i = 0; i < len; ++i) {
        crc ^= data[i];
        for (int b = 0; b < 8; ++b) {
            const uint32_t mask = -(crc & 1u);
            crc = (crc >> 1) ^ (0xEDB88320u & mask);
        }
    }
    return ~crc;
}

uint16_t parse_button_mask(const std::string& spec) {
    uint16_t mask = 0;
    std::stringstream ss(spec);
    std::string tok;
    while (std::getline(ss, tok, '+')) {
        std::string u;
        for (char c : tok) u.push_back(static_cast<char>(std::toupper(static_cast<unsigned char>(c))));
        if (u == "START") mask |= Ds2Btn::START;
        else if (u == "SELECT") mask |= Ds2Btn::SELECT;
        else if (u == "CROSS" || u == "X") mask |= Ds2Btn::CROSS;
        else if (u == "CIRCLE" || u == "O") mask |= Ds2Btn::CIRCLE;
        else if (u == "SQUARE") mask |= Ds2Btn::SQUARE;
        else if (u == "TRIANGLE") mask |= Ds2Btn::TRIANGLE;
        else if (u == "UP") mask |= Ds2Btn::UP;
        else if (u == "DOWN") mask |= Ds2Btn::DOWN;
        else if (u == "LEFT") mask |= Ds2Btn::LEFT;
        else if (u == "RIGHT") mask |= Ds2Btn::RIGHT;
        else if (u == "L1") mask |= Ds2Btn::L1;
        else if (u == "R1") mask |= Ds2Btn::R1;
        else if (u == "L2") mask |= Ds2Btn::L2;
        else if (u == "R2") mask |= Ds2Btn::R2;
        else if (u == "L3") mask |= Ds2Btn::L3;
        else if (u == "R3") mask |= Ds2Btn::R3;
    }
    return mask;
}

void parse_input_script(const std::string& arg, std::vector<ScriptedInputEvent>& out) {
    // Format: vblank:TOKEN[+TOKEN...]:duration_vblanks[,...]
    // Tokens may be button names (START, CROSS, ...) or analog axes (LX=0..255, LY=..., RX=..., RY=...).
    std::stringstream ss(arg);
    std::string item;
    while (std::getline(ss, item, ',')) {
        if (item.empty()) continue;
        const size_t c1 = item.find(':');
        if (c1 == std::string::npos) continue;
        const size_t c2 = item.find(':', c1 + 1);
        ScriptedInputEvent ev{};
        ev.start_vblank = std::strtoull(item.substr(0, c1).c_str(), nullptr, 10);
        const std::string spec = (c2 == std::string::npos) ? item.substr(c1 + 1)
                                                           : item.substr(c1 + 1, c2 - c1 - 1);
        const uint64_t dur = (c2 == std::string::npos)
                                 ? 6ULL
                                 : std::max<uint64_t>(1ULL, std::strtoull(item.substr(c2 + 1).c_str(), nullptr, 10));
        ev.end_vblank = ev.start_vblank + dur;
        std::stringstream ts(spec);
        std::string tok;
        while (std::getline(ts, tok, '+')) {
            const size_t eq = tok.find('=');
            if (eq != std::string::npos) {
                std::string k;
                for (char c : tok.substr(0, eq)) k.push_back(static_cast<char>(std::toupper(static_cast<unsigned char>(c))));
                const uint8_t v = static_cast<uint8_t>(std::clamp(std::atoi(tok.substr(eq + 1).c_str()), 0, 255));
                if (k == "LX") ev.lx = v;
                else if (k == "LY") ev.ly = v;
                else if (k == "RX") ev.rx = v;
                else if (k == "RY") ev.ry = v;
            } else {
                ev.buttons |= parse_button_mask(tok);
            }
        }
        out.push_back(ev);
    }
}

float parse_aspect(const std::string& s) {
    if (s == "4:3")   return 4.0f / 3.0f;
    if (s == "16:9")  return 16.0f / 9.0f;
    if (s == "16:10") return 16.0f / 10.0f;
    if (s == "21:9")  return 21.0f / 9.0f;
    if (s == "32:9")  return 32.0f / 9.0f;
    const size_t colon = s.find(':');
    if (colon != std::string::npos) {
        const float num = parse_float_c(s.substr(0, colon), 0.0f);
        const float den = parse_float_c(s.substr(colon + 1), 0.0f);
        if (num > 0.0f && den > 0.0f) {
            const float r = num / den;
            if (r >= 1.0f && r <= 4.5f) return r;
        }
    }
    const float v = parse_float_c(s, 16.0f / 9.0f);
    return (v >= 1.0f && v <= 4.5f) ? v : (16.0f / 9.0f);
}

void print_usage(const char* argv0) {
    std::printf(
        "SiliconiumCOD3 — Original Native ARM64 PS2 Engine for Call of Duty 3\n"
        "Usage: %s [options]\n"
        "  --iso <path>            PS2 Call of Duty 3 (USA) ISO path (required unless --elf)\n"
        "  --elf <path>            Optional direct ELF32/MIPS binary override\n"
        "  --headless              Run offscreen with Metal headless target (default)\n"
        "  --windowed              Open native macOS Cocoa + CAMetalLayer window\n"
        "  --fullscreen            Open native macOS fullscreen window\n"
        "  --scale <1..6>          Internal render scale (1=native, 2=2x, 4=1440p, 6=4K)\n"
        "  --output-res <WxH>      Override output/present resolution (e.g. 3840x2160 for MetalFX 4K)\n"
        "  --aspect <ratio>        4:3 | 16:9 | 21:9 | 32:9 | float (default: 16:9)\n"
        "  --fov <60..100>         Camera FOV in degrees (cg_fov base; default: 65 = 81 deg @ 16:9)\n"
        "  --hz <0|30..240>        Target presentation Hz (0 = uncapped, default: 160)\n"
        "  --aniso <1..16>         Hardware anisotropic filtering (default: 8)\n"
        "  --mouse-sens <F>        Raw mouse look sensitivity multiplier (default: 1.0)\n"
        "  --deadzone <F>          Controller stick deadzone 0.00..0.45 (default: 0.12)\n"
        "  --mouse-invert          Invert vertical aim axis (also --no-mouse-invert)\n"
        "  --direct-mouse          Enable raw mouse look capture (also --no-direct-mouse)\n"
        "  --rumble / --no-rumble  Enable or disable controller rumble\n"
        "  --sharpen / --no-sharpen Enable or disable post-sharpen hint\n"
        "  --metalfx / --no-metalfx Enable or disable Apple MetalFX spatial upscaling (default: off)\n"
        "  --show-stats            Enable periodic runtime performance telemetry\n"
        "  --fill-screen           Fill display aspect ratio\n"
        "  --max-vblanks <N>       Stop after N PS2 VBlanks (0 = unlimited)\n"
        "  --max-frames <N>        Stop after N unique GS display frames (0 = unlimited)\n"
        "  --max-seconds <S>       Stop after S wall-clock seconds (0 = unlimited)\n"
        "  --capture-png <path>    Write final Metal frame to PNG\n"
        "  --capture-dir <dir>     Directory for periodic PNG captures\n"
        "  --capture-every <N>     Capture PNG every N VBlanks into --capture-dir\n"
        "  --bench-from-vblank <N> Report steady-state gameplay FPS/GPU/audio window starting at VBlank N\n"
        "  --mc-dir <dir>          Isolated virtual memory card directory\n"
        "  --state-dir <dir>       Save state slots directory (slot_01.sstate..slot_10.sstate)\n"
        "  --load-slot <1..10>     Immediately load save state slot N on boot (from --state-dir)\n"
        "  --controls-file <path>  Persistent remappable Keyboard/Mouse/Controller config file\n"
        "  --cache-dir <dir>       Metal MTLBinaryArchive PSO cache directory\n"
        "  --input <script>        Scripted DS2 input: vb:BTN+BTN:dur,...\n"
        "  --no-ee-jit             Force EE R5900 interpreter mode\n"
        "  --no-vu-jit             Force VU0/VU1 interpreter mode\n"
        "  --no-mtgs               Disable dedicated MTGS/Metal render thread (single-threaded)\n"
        "  --mtvu / --no-mtvu      Enable or disable dedicated MTVU VIF1+VU1 thread (default: on with MTGS)\n"
        "  --enable-audio          Enable live CoreAudio 48 kHz SPU2 output\n"
        "  --no-audio              Disable CoreAudio output\n"
        "  --no-fps-unlock         Disable COD3 60/160 Hz divisor unlock\n"
        "  --high-hz-unlock        Enable true 1.00x >60 Hz DISPFB1 flip unlock in headless mode\n"
        "  --zero-popin / --no-zero-popin Enable or disable instant full-detail LOD0 & Hor+ frustum culling\n"
        "  --skip-movies           Hint COD3 patches to skip intro movies\n"
        "  --log-level <lvl>       err | warn | info | debug | trace\n",
        argv0);
}

bool parse_cli(int argc, char** argv, CliOptions& opt) {
    for (int i = 1; i < argc; ++i) {
        const std::string a = argv[i];
        auto need_val = [&](const char* flag) -> const char* {
            if (i + 1 >= argc) {
                std::fprintf(stderr, "Missing value for %s\n", flag);
                return nullptr;
            }
            return argv[++i];
        };
        if (a == "-h" || a == "--help") {
            print_usage(argv[0]);
            std::exit(0);
        } else if (a == "--iso") {
            const char* v = need_val("--iso"); if (!v) return false; opt.iso_path = v;
        } else if (a == "--elf") {
            const char* v = need_val("--elf"); if (!v) return false; opt.elf_path = v;
        } else if (a == "--headless") {
            opt.headless = true; opt.fullscreen = false;
        } else if (a == "--windowed") {
            opt.headless = false; opt.fullscreen = false; opt.enable_audio = true;
        } else if (a == "--fullscreen") {
            opt.headless = false; opt.fullscreen = true; opt.enable_audio = true;
        } else if (a == "--scale") {
            const char* v = need_val("--scale"); if (!v) return false;
            opt.scale = std::clamp(std::atoi(v), 1, 6);
        } else if (a == "--output-res") {
            const char* v = need_val("--output-res"); if (!v) return false;
            const std::string s = v;
            const size_t xp = s.find_first_of("xX");
            if (xp == std::string::npos) {
                std::fprintf(stderr, "Invalid --output-res '%s' (expected WxH, e.g. 3840x2160)\n", v);
                return false;
            }
            const int w = std::atoi(s.substr(0, xp).c_str());
            const int h = std::atoi(s.substr(xp + 1).c_str());
            if (w < 320 || h < 240) {
                std::fprintf(stderr, "Invalid --output-res '%s' (must be >= 320x240)\n", v);
                return false;
            }
            opt.output_width  = static_cast<uint32_t>(std::clamp(w, 320, 7680)) & ~1u;
            opt.output_height = static_cast<uint32_t>(std::clamp(h, 240, 4320)) & ~1u;
        } else if (a == "--aspect") {
            const char* v = need_val("--aspect"); if (!v) return false;
            opt.aspect_ratio = parse_aspect(v);
        } else if (a == "--fov") {
            const char* v = need_val("--fov"); if (!v) return false;
            opt.fov_deg     = std::clamp(parse_float_c(v, kDefaultFovDeg), kMinFovDeg, kMaxFovDeg);
            opt.fov_cli_set = true;
        } else if (a == "--hz") {
            const char* v = need_val("--hz"); if (!v) return false;
            const int hz = std::atoi(v);
            opt.target_hz = (hz <= 0) ? 0 : std::clamp(hz, 30, 240);
        } else if (a == "--aniso") {
            const char* v = need_val("--aniso"); if (!v) return false;
            opt.anisotropy = std::clamp(std::atoi(v), 1, 16);
        } else if (a == "--mouse-sens") {
            const char* v = need_val("--mouse-sens"); if (!v) return false;
            opt.mouse_sens = std::clamp(parse_float_c(v, 1.0f), 0.05f, 10.0f);
        } else if (a == "--deadzone") {
            const char* v = need_val("--deadzone"); if (!v) return false;
            opt.deadzone = std::clamp(parse_float_c(v, 0.12f), 0.0f, 0.45f);
        } else if (a == "--invert-y" || a == "--mouse-invert") {
            opt.invert_y = true;
        } else if (a == "--no-mouse-invert") {
            opt.invert_y = false;
        } else if (a == "--direct-mouse") {
            opt.direct_mouse = true;
        } else if (a == "--no-direct-mouse") {
            opt.direct_mouse = false;
        } else if (a == "--rumble") {
            opt.rumble = true;
        } else if (a == "--no-rumble") {
            opt.rumble = false;
        } else if (a == "--sharpen") {
            opt.sharpen = true;
        } else if (a == "--no-sharpen") {
            opt.sharpen = false;
        } else if (a == "--metalfx") {
            opt.enable_metalfx = true;
        } else if (a == "--no-metalfx") {
            opt.enable_metalfx = false;
        } else if (a == "--show-stats") {
            opt.show_stats = true;
        } else if (a == "--no-show-stats") {
            opt.show_stats = false;
        } else if (a == "--fill-screen") {
            opt.fill_screen = true;
        } else if (a == "--no-fill-screen") {
            opt.fill_screen = false;
        } else if (a == "--max-vblanks") {
            const char* v = need_val("--max-vblanks"); if (!v) return false;
            opt.max_vblanks = std::strtoull(v, nullptr, 10);
        } else if (a == "--max-frames") {
            const char* v = need_val("--max-frames"); if (!v) return false;
            opt.max_gs_frames = std::strtoull(v, nullptr, 10);
        } else if (a == "--max-seconds") {
            const char* v = need_val("--max-seconds"); if (!v) return false;
            double secs = 0.0;
            if (parse_double_c(v, secs) && secs >= 0.0) opt.max_seconds = secs;
        } else if (a == "--capture-png") {
            const char* v = need_val("--capture-png"); if (!v) return false;
            opt.capture_png = v;
        } else if (a == "--capture-dir") {
            const char* v = need_val("--capture-dir"); if (!v) return false;
            opt.capture_dir = v;
        } else if (a == "--capture-every") {
            const char* v = need_val("--capture-every"); if (!v) return false;
            opt.capture_every = std::strtoull(v, nullptr, 10);
        } else if (a == "--bench-from-vblank") {
            const char* v = need_val("--bench-from-vblank"); if (!v) return false;
            opt.bench_from_vb = std::strtoull(v, nullptr, 10);
        } else if (a == "--mc-dir") {
            const char* v = need_val("--mc-dir"); if (!v) return false;
            opt.mc_dir = v;
        } else if (a == "--state-dir") {
            const char* v = need_val("--state-dir"); if (!v) return false;
            opt.state_dir = v;
        } else if (a == "--load-slot") {
            const char* v = need_val("--load-slot"); if (!v) return false;
            opt.load_slot = std::clamp(std::atoi(v), 1, kNumSaveSlots);
        } else if (a == "--controls-file") {
            const char* v = need_val("--controls-file"); if (!v) return false;
            opt.controls_file = v;
        } else if (a == "--cache-dir") {
            const char* v = need_val("--cache-dir"); if (!v) return false;
            opt.cache_dir = v;
        } else if (a == "--input") {
            const char* v = need_val("--input"); if (!v) return false;
            parse_input_script(v, opt.input_events);
        } else if (a == "--no-ee-jit") {
            opt.use_ee_jit = false;
        } else if (a == "--no-vu-jit") {
            opt.use_vu_jit = false;
        } else if (a == "--mtgs") {
            opt.use_mtgs = true;
        } else if (a == "--no-mtgs") {
            opt.use_mtgs = false;
        } else if (a == "--mtvu") {
            opt.use_mtvu = true;
        } else if (a == "--no-mtvu") {
            opt.use_mtvu = false;
        } else if (a == "--enable-audio") {
            opt.enable_audio = true;
        } else if (a == "--no-audio") {
            opt.enable_audio = false;
        } else if (a == "--fps-unlock") {
            opt.fps_unlock = true;
        } else if (a == "--no-fps-unlock") {
            opt.fps_unlock = false;
        } else if (a == "--high-hz-unlock") {
            opt.high_hz_headless = true;
        } else if (a == "--zero-popin") {
            opt.enable_zero_popin = true;
        } else if (a == "--no-zero-popin") {
            opt.enable_zero_popin = false;
        } else if (a == "--skip-movies") {
            opt.skip_movies = true;
        } else if (a == "--pace") {
            opt.pace_headless = true;
        } else if (a == "--log-level") {
            const char* v = need_val("--log-level"); if (!v) return false;
            const std::string s = v;
            if (s == "err" || s == "error") opt.log_level = LogLevel::Error;
            else if (s == "warn") opt.log_level = LogLevel::Warn;
            else if (s == "info") opt.log_level = LogLevel::Info;
            else if (s == "debug") opt.log_level = LogLevel::Debug;
            else if (s == "trace") opt.log_level = LogLevel::Trace;
        } else {
            std::fprintf(stderr, "Unknown option: %s\n", a.c_str());
            return false;
        }
    }
    return true;
}

struct ElfLoadInfo {
    uint32_t entry_pc   = 0;
    uint32_t gp_value   = 0;
    uint32_t load_start = 0xFFFFFFFFu;
    uint32_t load_end   = 0;
    uint32_t crc32      = 0;
};

template <typename T>
T read_le(const uint8_t* p) noexcept {
    T v{};
    std::memcpy(&v, p, sizeof(T));
    return v;
}

bool load_elf32_mips(const std::vector<uint8_t>& elf, Memory& mem, ElfLoadInfo& out) {
    if (elf.size() < 52) {
        log_msg(LogLevel::Error, "elf", "ELF buffer too small (%zu bytes)", elf.size());
        return false;
    }
    if (elf[0] != 0x7Fu || elf[1] != 'E' || elf[2] != 'L' || elf[3] != 'F') {
        log_msg(LogLevel::Error, "elf", "Invalid ELF magic");
        return false;
    }
    if (elf[4] != 1u || elf[5] != 1u) {
        log_msg(LogLevel::Error, "elf", "Expected 32-bit little-endian ELF");
        return false;
    }

    const uint16_t e_machine   = read_le<uint16_t>(elf.data() + 18);
    const uint32_t e_entry     = read_le<uint32_t>(elf.data() + 24);
    const uint32_t e_phoff     = read_le<uint32_t>(elf.data() + 28);
    const uint32_t e_shoff     = read_le<uint32_t>(elf.data() + 32);
    const uint16_t e_phentsize = read_le<uint16_t>(elf.data() + 42);
    const uint16_t e_phnum     = read_le<uint16_t>(elf.data() + 44);
    const uint16_t e_shentsize = read_le<uint16_t>(elf.data() + 46);
    const uint16_t e_shnum     = read_le<uint16_t>(elf.data() + 48);

    if (e_machine != 8u) {
        log_msg(LogLevel::Error, "elf", "Unexpected ELF e_machine=%u (expected MIPS=8)", e_machine);
        return false;
    }

    out = ElfLoadInfo{};
    out.entry_pc = e_entry;
    out.crc32    = crc32_compute(elf.data(), elf.size());

    int loaded_segs = 0;
    for (uint16_t i = 0; i < e_phnum; ++i) {
        const size_t off = static_cast<size_t>(e_phoff) + static_cast<size_t>(i) * e_phentsize;
        if (off + 32 > elf.size()) break;
        const uint32_t p_type   = read_le<uint32_t>(elf.data() + off + 0);
        const uint32_t p_offset = read_le<uint32_t>(elf.data() + off + 4);
        const uint32_t p_vaddr  = read_le<uint32_t>(elf.data() + off + 8);
        const uint32_t p_filesz = read_le<uint32_t>(elf.data() + off + 16);
        const uint32_t p_memsz  = read_le<uint32_t>(elf.data() + off + 20);
        if (p_type != 1u || p_memsz == 0u) continue; // PT_LOAD

        if (p_filesz > p_memsz ||
            static_cast<size_t>(p_offset) > elf.size() ||
            static_cast<size_t>(p_filesz) > elf.size() - static_cast<size_t>(p_offset)) {
            log_msg(LogLevel::Error, "elf", "PT_LOAD[%u] exceeds ELF file bounds", i);
            return false;
        }
        const uint32_t va_off = p_vaddr & EE_RAM_MASK;
        if (p_memsz > EE_RAM_SIZE || va_off > EE_RAM_SIZE - p_memsz) {
            log_msg(LogLevel::Error, "elf", "PT_LOAD[%u] exceeds 32 MiB EE RAM", i);
            return false;
        }
        if (p_filesz > 0) {
            mem.write_ram_bulk(va_off, elf.data() + p_offset, p_filesz);
        }
        if (p_memsz > p_filesz) {
            std::memset(mem.ram() + va_off + p_filesz, 0, p_memsz - p_filesz);
            mem.invalidate_code_range(va_off + p_filesz, p_memsz - p_filesz);
        }

        out.load_start = std::min(out.load_start, p_vaddr);
        out.load_end   = std::max(out.load_end, p_vaddr + p_memsz);
        loaded_segs++;
        log_msg(LogLevel::Info, "elf",
                "Loaded PT_LOAD[%u]: va=0x%08X filesz=0x%X memsz=0x%X",
                i, p_vaddr, p_filesz, p_memsz);
    }

    if (loaded_segs == 0) {
        log_msg(LogLevel::Error, "elf", "No PT_LOAD segments found in ELF");
        return false;
    }

    // Parse SHT_MIPS_REGINFO (0x70000006) for exact initial $gp value
    constexpr uint32_t SHT_MIPS_REGINFO = 0x70000006u;
    for (uint16_t i = 0; i < e_shnum; ++i) {
        const size_t off = static_cast<size_t>(e_shoff) + static_cast<size_t>(i) * e_shentsize;
        if (off + 40 > elf.size()) break;
        const uint32_t sh_type   = read_le<uint32_t>(elf.data() + off + 4);
        const uint32_t sh_offset = read_le<uint32_t>(elf.data() + off + 16);
        const uint32_t sh_size   = read_le<uint32_t>(elf.data() + off + 20);
        if (sh_type == SHT_MIPS_REGINFO && sh_size >= 24 &&
            static_cast<size_t>(sh_offset) <= elf.size() &&
            elf.size() - static_cast<size_t>(sh_offset) >= 24u) {
            out.gp_value = read_le<uint32_t>(elf.data() + sh_offset + 20);
            break;
        }
    }
    if (out.gp_value == 0 && out.entry_pc == COD3_USA_ENTRY_PC) {
        out.gp_value = COD3_USA_GP_VALUE;
    }

    log_msg(LogLevel::Info, "elf",
            "ELF ready: entry=0x%08X gp=0x%08X span=0x%08X..0x%08X crc32=0x%08X",
            out.entry_pc, out.gp_value, out.load_start, out.load_end, out.crc32);
    return true;
}

bool read_host_file(const std::string& path, std::vector<uint8_t>& out) {
    std::ifstream f(path, std::ios::binary | std::ios::ate);
    if (!f) return false;
    const std::streamsize sz = f.tellg();
    if (sz <= 0) return false;
    f.seekg(0, std::ios::beg);
    out.resize(static_cast<size_t>(sz));
    return static_cast<bool>(f.read(reinterpret_cast<char*>(out.data()), sz));
}

} // namespace
} // namespace cod3

int main(int argc, char** argv) {
    using namespace cod3;

    // Ignore SIGPIPE so detached or parent-closed stdout/stderr pipes never terminate COD3 mid-game.
    std::signal(SIGPIPE, SIG_IGN);

    CliOptions opt{};
    if (!parse_cli(argc, argv, opt)) {
        return 2;
    }
    set_log_level(opt.log_level);

    // Install clean shutdown signal handlers so Siliconium Stop flushes mc0 & MTLBinaryArchive cleanly
    g_signal_quit.store(false, std::memory_order_relaxed);
    std::signal(SIGTERM, handle_term_signal);
    std::signal(SIGINT, handle_term_signal);

    if (opt.state_dir.empty()) {
        if (opt.mc_dir != ".build/cod3-mc0" && !opt.mc_dir.empty()) {
            const auto parent = std::filesystem::path(opt.mc_dir).parent_path();
            opt.state_dir = (parent.empty() ? std::filesystem::path("savestates") : (parent / "savestates")).string();
        } else {
            opt.state_dir = ".build/cod3-savestates";
        }
    }
    if (opt.controls_file.empty()) {
        if (opt.mc_dir != ".build/cod3-mc0" && !opt.mc_dir.empty()) {
            const auto parent = std::filesystem::path(opt.mc_dir).parent_path();
            opt.controls_file = (parent.empty() ? std::filesystem::path("controls.conf") : (parent / "controls.conf")).string();
        } else {
            opt.controls_file = ".build/cod3-controls.conf";
        }
    }

    if (!opt.mc_dir.empty()) {
        std::error_code ec;
        std::filesystem::create_directories(opt.mc_dir, ec);
    }
    if (!opt.cache_dir.empty()) {
        std::error_code ec;
        std::filesystem::create_directories(opt.cache_dir, ec);
    }
    if (!opt.capture_dir.empty()) {
        std::error_code ec;
        std::filesystem::create_directories(opt.capture_dir, ec);
    }

    // Load persistent remappable controls (Modern FPS LT/RT default when controls.conf does not yet exist)
    ControlsConfig controls_cfg = ControlsConfig::make_defaults();
    const bool loaded_controls_file = load_controls_file(opt.controls_file, controls_cfg);
    if (!loaded_controls_file) {
        controls_cfg.mouse_sensitivity = std::clamp(opt.mouse_sens, 0.2f, 4.0f);
        controls_cfg.deadzone          = std::clamp(opt.deadzone, 0.0f, 0.45f);
        controls_cfg.mouse_invert_y    = opt.invert_y;
        controls_cfg.pad_invert_y      = opt.invert_y;
        controls_cfg.direct_mouse      = opt.direct_mouse;
        controls_cfg.rumble            = opt.rumble;
    } else {
        log_msg(LogLevel::Info, "controls", "Loaded controls config from %s (preset=%s, fov=%.0f)",
                opt.controls_file.c_str(),
                controls_cfg.controller_preset == ControllerPreset::ModernFPS ? "modern" : "classic",
                controls_cfg.fov_deg);
    }
    if (opt.fov_cli_set) {
        controls_cfg.fov_deg = opt.fov_deg;
    }

    SaveStateManager save_mgr(opt.state_dir);

    // ------------------------------------------------------------------------
    // 1. Construct and wire the complete clean-room PS2-to-ARM64 Machine
    // ------------------------------------------------------------------------
    Machine machine{};
    Memory mem{};
    if (!mem.init()) {
        log_msg(LogLevel::Error, "boot", "Failed to allocate EE/IOP RAM");
        return 1;
    }
    mem.attach(&machine);

    EeState ee_state{};
    auto vu0_state = std::make_unique<VuState>();
    auto vu1_state = std::make_unique<VuState>();

    VuInterp   vu_interp{};
    VuJitArm64 vu_jit{};
    Dmac       dmac(machine);
    Vif        vif0(0, machine);
    Vif        vif1(1, machine);
    Gif        gif(machine);
    Gs         gs(&machine);
    MetalRenderer renderer{};
    std::unique_ptr<MtgsEngine> mtgs;
    std::unique_ptr<MtvuEngine> mtvu;
    Kernel     kernel(machine);
    IopSif     iop(machine);
    Spu2       spu2(&machine);
    Ipu        ipu(&machine);
    EeInterp   ee_interp(machine);
    EeJit      ee_jit(machine);
    Platform   platform{};
    Cod3Patches patches(machine);

    uint64_t current_vblank = 0;

    machine.mem       = &mem;
    machine.ee_state  = &ee_state;
    machine.ee_interp = &ee_interp;
    machine.ee_jit    = &ee_jit;
    machine.vu0_state = vu0_state.get();
    machine.vu1_state = vu1_state.get();
    machine.vu_interp = &vu_interp;
    machine.vu_jit    = &vu_jit;
    machine.dmac      = &dmac;
    machine.vif0      = &vif0;
    machine.vif1      = &vif1;
    machine.gif       = &gif;
    machine.gs_sink   = &gs;
    machine.gs        = &gs;
    machine.renderer  = &renderer;
    machine.kernel    = &kernel;
    machine.iop       = &iop;
    machine.spu2      = &spu2;
    machine.ipu       = &ipu;
    machine.platform  = &platform;
    machine.patches   = &patches;

    // Reset hardware subsystems
    vu_interp.reset(*vu0_state, false);
    vu_interp.reset(*vu1_state, true);
    vu0_state->vu1_peer    = vu1_state.get();
    vu0_state->machine_ptr = &machine;
    vu1_state->gif_ptr     = &gif;
    vu1_state->machine_ptr = &machine;
    uint64_t trace_xgkick_count = 0;
    if (opt.log_level == LogLevel::Trace) {
        vu1_state->xgkick_user = &trace_xgkick_count;
        vu1_state->xgkick_cb = [](VuState* s, uint32_t qw, void* user) {
            auto* cnt = static_cast<uint64_t*>(user);
            if (*cnt < 8) {
                const uint64_t* q0 = reinterpret_cast<const uint64_t*>(s->data_mem + (((qw + 0u) & 0x3FFu) << 4));
                const uint64_t* q1 = reinterpret_cast<const uint64_t*>(s->data_mem + (((qw + 1u) & 0x3FFu) << 4));
                const uint64_t* q2 = reinterpret_cast<const uint64_t*>(s->data_mem + (((qw + 2u) & 0x3FFu) << 4));
                log_msg(LogLevel::Trace, "xgkick",
                        "#%llu pc=0x%04X tpc=0x%03X qw=%u top=%u itop=%u tag=(lo=0x%016llX hi=0x%016llX) q1=(0x%016llX,0x%016llX) q2=(0x%016llX,0x%016llX)",
                        static_cast<unsigned long long>(*cnt), s->pc, s->tpc, qw, s->top, s->itop,
                        static_cast<unsigned long long>(q0[0]), static_cast<unsigned long long>(q0[1]),
                        static_cast<unsigned long long>(q1[0]), static_cast<unsigned long long>(q1[1]),
                        static_cast<unsigned long long>(q2[0]), static_cast<unsigned long long>(q2[1]));
                (*cnt)++;
            }
            if (s->gif_ptr) s->gif_ptr->kick_path1(s->data_mem, qw);
        };
    }

    vu_jit.attach_interp(&vu_interp);
    if (opt.use_vu_jit) {
        if (!vu_jit.init(32u * 1024u * 1024u)) {
            log_msg(LogLevel::Warn, "vu", "VuJitArm64 init failed; falling back to VU interpreter");
            vu_jit.set_enabled(false);
        }
    } else {
        vu_jit.set_enabled(false);
    }

    if (opt.use_ee_jit) {
        if (!ee_jit.init()) {
            log_msg(LogLevel::Warn, "ee", "EeJit init failed; falling back to EE interpreter");
            ee_jit.set_enabled(false);
        }
    } else {
        ee_jit.set_enabled(false);
    }

    dmac.reset();
    vif0.reset();
    vif1.reset();
    gif.reset();
    gs.reset();
    kernel.reset();
    iop.reset();
    spu2.reset();
    ipu.reset();

    // ------------------------------------------------------------------------
    // 2. Initialize Platform (strictly headless by default) & MetalRenderer
    // ------------------------------------------------------------------------
    const uint32_t base_h = 448u * static_cast<uint32_t>(opt.scale);
    const uint32_t def_h  = std::min<uint32_t>(2160u, std::max<uint32_t>(448u, base_h));
    const uint32_t def_w  = static_cast<uint32_t>(std::lround(static_cast<double>(def_h) * opt.aspect_ratio)) & ~1u;
    const uint32_t out_w  = (opt.output_width > 0u && opt.output_height > 0u) ? opt.output_width : def_w;
    const uint32_t out_h  = (opt.output_width > 0u && opt.output_height > 0u) ? opt.output_height : def_h;

    PlatformConfig pcfg{};
    pcfg.width             = out_w;
    pcfg.height            = out_h;
    pcfg.target_hz         = opt.target_hz;
    pcfg.headless          = opt.headless;
    pcfg.fullscreen        = opt.fullscreen;
    pcfg.vsync             = !opt.headless && (opt.target_hz > 0);
    pcfg.enable_audio      = opt.enable_audio;
    pcfg.enable_rumble     = controls_cfg.rumble;
    pcfg.mouse_sensitivity = controls_cfg.mouse_sensitivity;
    pcfg.deadzone          = controls_cfg.deadzone;
    pcfg.invert_y          = controls_cfg.mouse_invert_y;
    pcfg.direct_mouse      = controls_cfg.direct_mouse;

    if (!platform.init(pcfg)) {
        log_msg(LogLevel::Error, "platform", "Platform initialization failed");
        return 1;
    }
    platform.set_controls_file_path(opt.controls_file);
    platform.set_controls_config(controls_cfg);
    platform.set_save_slots(save_mgr.list_slots());
    const int disp_max_hz = opt.headless ? 0 : platform.display_max_hz();
    if (!opt.headless) {
        log_msg(LogLevel::Info, "platform", "Display max refresh: %d Hz (target=%d Hz, vsync=%d, rumble=%d)",
                disp_max_hz, opt.target_hz, pcfg.vsync ? 1 : 0, pcfg.enable_rumble ? 1 : 0);
    }

    RendererConfig rcfg{};
    rcfg.scale         = opt.scale;
    rcfg.aspect_ratio  = opt.aspect_ratio;
    rcfg.anisotropy    = opt.anisotropy;
    rcfg.target_hz     = opt.target_hz;
    rcfg.vsync         = pcfg.vsync;
    rcfg.headless      = opt.headless;
    rcfg.fill_screen   = opt.fill_screen;
    rcfg.sharpen       = opt.sharpen;
    rcfg.output_width  = out_w;
    rcfg.output_height = out_h;
    rcfg.cache_dir     = opt.cache_dir;

    renderer.set_metalfx(opt.enable_metalfx);
    if (!renderer.init(rcfg, platform.metal_layer())) {
        log_msg(LogLevel::Error, "metal", "MetalRenderer initialization failed");
        return 1;
    }

    bool mtgs_active = false;
    bool mtvu_active = false;
    if (opt.use_mtgs) {
        mtgs = std::make_unique<MtgsEngine>(machine, renderer);
        if (mtgs->start()) {
            mtgs_active          = true;
            machine.gif          = &mtgs->gif_proxy();
            machine.gs_sink      = &mtgs->gs_proxy();
            machine.gs           = &mtgs->gs_proxy();
            vu1_state->gif_ptr   = &mtgs->gif_proxy();
            vu1_state->mtgs_ring = mtgs->ring_view();
            if (opt.use_mtvu) {
                mtvu = std::make_unique<MtvuEngine>(machine, *mtgs, *vu1_state, opt.use_vu_jit);
                if (mtvu->start()) {
                    mtvu_active           = true;
                    // Live VSync: cap MTVU depth to 1 so EE || MTVU || MTGS stays concurrent
                    // while keeping total input-to-photon queue depth at ~2 frames (~12 ms).
                    mtvu->set_max_frames_in_flight(pcfg.vsync ? 1ULL : MtvuEngine::kMaxFramesInFlight);
                    machine.vif1          = &mtvu->vif1_proxy();
                    machine.gif           = &mtvu->gif_proxy();
                    machine.gs_sink       = &mtvu->gs_proxy();
                    machine.gs            = &mtvu->gs_proxy();
                    machine.mtvu_sync_fn  = &MtvuEngine::sync_trampoline;
                    machine.mtvu_sync_ctx = mtvu.get();
                } else {
                    log_msg(LogLevel::Warn, "mtvu", "Failed to start MTVU ring/thread; falling back to single-threaded VU1");
                    mtvu.reset();
                }
            }
        } else {
            log_msg(LogLevel::Warn, "mtgs", "Failed to start MTGS ring/thread; falling back to single-threaded GS");
            mtgs.reset();
        }
    }
    if (!mtgs_active) {
        gs.attach_renderer(&renderer);
    }

    Gs* active_gs = mtvu_active ? &mtvu->gs_proxy() : (mtgs_active ? &mtgs->gs_proxy() : &gs);

    uint64_t gs_frames_presented = 0;
    bool     suppress_vblank_flip_count = false;
    active_gs->on_irq = [&](GsIrqEvent ev, uint32_t) {
        (void)ev;
        kernel.raise_intc(IntcCause::GS);
    };
    active_gs->on_display_flip = [&](const GsDisplayInfo& disp) {
        if (suppress_vblank_flip_count) {
            return;
        }
        gs_frames_presented++;
        patches.on_frame_begin(gs_frames_presented);
        if (opt.log_level >= LogLevel::Debug &&
            (gs_frames_presented <= 10 || (gs_frames_presented % 100) == 0)) {
            log_msg(LogLevel::Debug, "disp",
                    "frame=%llu fbp=0x%X fbw=%u psm=0x%02X %ux%u smode2=0x%llX disp1=0x%llX disp2=0x%llX dispfb1=0x%llX dispfb2=0x%llX",
                    static_cast<unsigned long long>(gs_frames_presented),
                    disp.fbp, disp.fbw, static_cast<unsigned>(disp.psm), disp.width, disp.height,
                    static_cast<unsigned long long>(disp.smode2),
                    static_cast<unsigned long long>(disp.display1),
                    static_cast<unsigned long long>(disp.display2),
                    static_cast<unsigned long long>(disp.dispfb1),
                    static_cast<unsigned long long>(disp.dispfb2));
        }
    };

    // ------------------------------------------------------------------------
    // 3. Mount COD3 ISO9660 & Load SLUS_214.26 ELF into EE RAM
    // ------------------------------------------------------------------------
    if (opt.iso_path.empty() && opt.elf_path.empty()) {
        log_msg(LogLevel::Error, "boot", "No --iso or --elf path provided; pass --iso <path/to/COD3.iso>");
        return 2;
    }
    if (!opt.iso_path.empty()) {
        if (!iop.open_iso(opt.iso_path)) {
            log_msg(LogLevel::Error, "iso", "Failed to open ISO: %s", opt.iso_path.c_str());
            return 1;
        }
    }
    iop.set_memcard_dir(opt.mc_dir);

    std::vector<uint8_t> elf_bytes;
    if (!opt.elf_path.empty()) {
        if (!read_host_file(opt.elf_path, elf_bytes)) {
            log_msg(LogLevel::Error, "elf", "Failed to read ELF file: %s", opt.elf_path.c_str());
            return 1;
        }
    } else {
        std::string boot_elf = "SLUS_214.26";
        std::vector<uint8_t> cnf_bytes;
        if (iop.iso().read_file("SYSTEM.CNF", cnf_bytes)) {
            const std::string parsed = parse_boot2_elf_from_system_cnf(cnf_bytes);
            if (!parsed.empty()) {
                boot_elf = parsed;
            }
        }
        if (!iop.iso().read_file(boot_elf, elf_bytes)) {
            if (boot_elf == "SLUS_214.26" || !iop.iso().read_file("SLUS_214.26", elf_bytes)) {
                log_msg(LogLevel::Error, "elf", "Failed to extract boot ELF '%s' from ISO: %s",
                        boot_elf.c_str(), opt.iso_path.c_str());
                return 1;
            }
            boot_elf = "SLUS_214.26";
        }
        log_msg(LogLevel::Info, "elf", "Booting ISO ELF '%s' (%zu bytes)", boot_elf.c_str(), elf_bytes.size());
    }

    ElfLoadInfo elf_info{};
    if (!load_elf32_mips(elf_bytes, mem, elf_info)) {
        return 1;
    }

    const uint32_t initial_sp = 0x01FF0000u;
    const uint32_t heap_start = (elf_info.load_end + 0xFFFFu) & ~0xFFFFu;
    ee_interp.reset(ee_state, elf_info.entry_pc, initial_sp, elf_info.gp_value);
    kernel.init_main_thread(elf_info.entry_pc, initial_sp, elf_info.gp_value, heap_start);

    Cod3PatchConfig patch_cfg{};
    patch_cfg.target_fps             = opt.target_hz;
    patch_cfg.aspect_ratio           = opt.aspect_ratio;
    patch_cfg.fov_deg                = controls_cfg.fov_deg;
    patch_cfg.mouse_sensitivity      = controls_cfg.mouse_sensitivity;
    patch_cfg.controller_sensitivity = controls_cfg.controller_sensitivity;
    patch_cfg.invert_y               = controls_cfg.mouse_invert_y;
    patch_cfg.enable_fps_unlock  = opt.fps_unlock;
    patch_cfg.allow_high_hz_flip = mtgs_active && (!opt.headless || opt.pace_headless || opt.high_hz_headless);
    patch_cfg.enable_mouse_aim   = controls_cfg.direct_mouse;
    patch_cfg.enable_zero_popin  = opt.enable_zero_popin;
    patch_cfg.auto_skip_movies   = opt.skip_movies;
    patches.configure(patch_cfg);
    patches.on_elf_loaded(elf_info.crc32, elf_info.entry_pc);
    if (patches.is_verified()) {
        ee_jit.set_idle_spin_pc(0x0035CBD0u);
    }
    platform.set_direct_mouse_viewangle(controls_cfg.direct_mouse && patches.is_verified());

    // Scripted + live DualShock 2 input provider
    iop.set_input_provider([&](int port) -> PadState {
        PadState st = platform.poll_pad(port);
        if (port == 0 && !opt.input_events.empty()) {
            for (const auto& ev : opt.input_events) {
                if (current_vblank >= ev.start_vblank && current_vblank < ev.end_vblank) {
                    st.buttons |= ev.buttons;
                    if (ev.lx != 128) st.lx = ev.lx;
                    if (ev.ly != 128) st.ly = ev.ly;
                    if (ev.rx != 128) st.rx = ev.rx;
                    if (ev.ry != 128) st.ry = ev.ry;
                }
            }
        }
        return st;
    });

    if (opt.enable_audio) {
        platform.start_audio(&spu2);
    }

    if (opt.load_slot >= 1 && opt.load_slot <= kNumSaveSlots) {
        if (mtvu_active) mtvu->sync();
        if (mtgs_active) mtgs->sync();
        Vif* prev_vif1    = machine.vif1;
        Gif* prev_gif     = machine.gif;
        GsSink* prev_sink = machine.gs_sink;
        Gs* prev_gs       = machine.gs;
        if (mtvu_active) {
            machine.vif1 = &mtvu->real_vif1();
        }
        if (mtgs_active) {
            machine.gif     = &mtgs->real_gif();
            machine.gs_sink = &mtgs->real_gs();
            machine.gs      = &mtgs->real_gs();
        }
        uint64_t loaded_vb = 0, loaded_gs = 0;
        std::string lerr;
        const bool ok = save_mgr.load_slot(opt.load_slot, machine, elf_info.crc32,
                                           loaded_vb, loaded_gs, lerr);
        machine.vif1    = prev_vif1;
        machine.gif     = prev_gif;
        machine.gs_sink = prev_sink;
        machine.gs      = prev_gs;
        if (!ok) {
            log_msg(LogLevel::Error, "savestate", "Failed to load --load-slot %d: %s", opt.load_slot, lerr.c_str());
            return 1;
        }
        current_vblank      = loaded_vb;
        gs_frames_presented = loaded_gs;
        patches.set_fov_deg(controls_cfg.fov_deg);
        if (mtgs_active) mtgs->sync_proxies_after_load();
        if (mtvu_active) mtvu->sync_proxies_after_load();
        log_msg(LogLevel::Info, "savestate", "Loaded --load-slot %d (vb=%llu gs=%llu)",
                opt.load_slot, static_cast<unsigned long long>(loaded_vb),
                static_cast<unsigned long long>(loaded_gs));
    }

    // ------------------------------------------------------------------------
    // 4. Main PS2 Execution Loop (Headless / Live)
    // ------------------------------------------------------------------------
    const double t_start = Platform::now_sec();
    bool     bench_started      = false;
    double   bench_t0           = 0.0;
    uint64_t bench_vb0          = 0;
    uint64_t bench_gs0          = 0;
    uint64_t bench_ee_cyc0      = 0;
    double   bench_spu2_peak    = 0.0;
    double   bench_gpu_ms_sum   = 0.0;
    uint64_t bench_gpu_samples  = 0;
    std::vector<float> audio_probe_buf(800u * 2u, 0.0f);
    double spu2_peak_amp = 0.0;
    uint64_t spu2_probe_frames = 0;

    // True 1.00x high-refresh (>60 Hz / uncapped) DISPFB1 flip tracking
    uint64_t total_ee_insns           = 0;
    uint64_t cur_run_c0               = 0;
    uint64_t last_flip_insns          = 0;
    uint64_t last_flip_fbp            = UINT64_MAX;
    uint64_t last_flip_vblank         = current_vblank;
    uint64_t last_flip_guest_cyc      = ee_state.cycle;
    uint64_t pending_carry_lag_cycles = 0;
    uint64_t clock_anchor_wall_ns     = Platform::now_ns();
    uint64_t clock_anchor_guest_cyc   = ee_state.cycle;
    uint64_t last_flip_wall_ns        = clock_anchor_wall_ns;
    bool     clock_anchor_primed      = false;
    bool     pending_high_hz_flip     = false;

    auto reset_high_hz_clock = [&]() {
        const uint64_t now_ns    = Platform::now_ns();
        clock_anchor_wall_ns     = now_ns;
        clock_anchor_guest_cyc   = ee_state.cycle;
        last_flip_wall_ns        = now_ns;
        clock_anchor_primed      = false;
        last_flip_guest_cyc      = ee_state.cycle;
        pending_carry_lag_cycles = 0ULL;
    };

    if (mtgs_active) {
        auto on_dispfb1 = [&](uint64_t val) {
            const uint64_t fbp = val & 0x1FFu;
            const uint64_t prev_fbp = last_flip_fbp;
            last_flip_fbp = fbp;
            if (!patches.is_high_hz_active() || mem.read32(0x0053CF04u) != 0u) return;
            if (fbp == prev_fbp) return;
            const uint64_t cur_insns =
                total_ee_insns + ((ee_state.cycle >= cur_run_c0) ? (ee_state.cycle - cur_run_c0) : 0ULL);
            if (cur_insns - last_flip_insns < 20000ULL) return;
            last_flip_insns  = cur_insns;
            last_flip_vblank = current_vblank;
            if (mtvu_active) {
                mtvu->present_flip();
            } else {
                mtgs->present_flip();
            }
            gs_frames_presented++;
            patches.on_frame_begin(gs_frames_presented);
            pending_high_hz_flip    = true;
            ee_state.exit_requested = 1;
        };
        if (mtvu_active) {
            mtvu->set_on_dispfb1_write(std::move(on_dispfb1));
        } else {
            mtgs->set_on_dispfb1_write(std::move(on_dispfb1));
        }
    }

    auto poll_mtvu_irqs = [&]() {
        if (!mtvu_active) return;
        if (mtvu->take_vif1_irq()) kernel.raise_intc(IntcCause::VIF1);
        if (mtvu->take_gs_irq())   kernel.raise_intc(IntcCause::GS);
    };

    auto run_ee_span = [&](uint64_t span_cycles) {
        uint64_t rem = span_cycles;
        // Drain any sub-flip 1.00x real-time lag carried across a 59.94 Hz VBlank boundary.
        // Advance last_flip_guest_cyc by the exact same step so carried lag from flip N
        // is never double-counted as execution cycles of frame N+1 (prevents 0.5x slow motion).
        if (pending_carry_lag_cycles > 0ULL && rem > 0ULL) {
            const uint64_t step = std::min<uint64_t>(pending_carry_lag_cycles, rem);
            ee_state.cycle      += step;
            last_flip_guest_cyc += step;
            kernel.tick_timers(step);
            iop.tick(step);
            dmac.poll_stall();
            poll_mtvu_irqs();
            kernel.dispatch_interrupts(ee_state);
            kernel.schedule(ee_state);
            pending_carry_lag_cycles -= step;
            rem -= step;
        }
        while (rem > 0 && !ee_state.halted) {
            if (mtvu_active) {
                poll_mtvu_irqs();
                if (ee_state.irq_pending) {
                    kernel.dispatch_interrupts(ee_state);
                    kernel.schedule(ee_state);
                }
            }
            const uint64_t next_ev    = std::max<uint64_t>(256ULL, kernel.cycles_until_next_event());
            const bool     dma_active = dmac.has_active_channel();
            const uint64_t max_slice  = dma_active ? EE_CYCLES_PER_HBLANK : (EE_CYCLES_PER_HBLANK * 4ULL);
            const uint64_t slice      = std::min<uint64_t>(rem, std::min<uint64_t>(max_slice, next_ev));

            uint64_t ran = 0;
            if (kernel.all_threads_waiting()) {
                if (mtvu_active && mtvu->has_pending_work()) {
                    mtvu->wait_for_irq_or_idle();
                    poll_mtvu_irqs();
                    ran = std::min<uint64_t>(rem, 256ULL);
                    ee_state.cycle += ran;
                } else {
                    ran = dma_active ? slice : std::min<uint64_t>(rem, next_ev);
                    ee_state.cycle += ran;
                }
            } else if (mtvu_active && patches.is_verified() &&
                       ee_state.pc >= 0x00369608u && ee_state.pc <= 0x003696CCu &&
                       !ee_state.in_delay_slot &&
                       !ee_state.irq_pending &&
                       mem.read32(0x0053EDD4u) == 0u &&
                       (mtvu->has_pending_work() || mtvu->has_pending_irq())) {
                // COD3 WaitForVif1FrameComplete (0x00369608..0x003696CC polling vif_done == 0):
                // Yield cleanly to MTVU until next VIF1/GS IRQ arrives or MTVU drains,
                // preventing EE from burning fake VBlanks / triggering COD3's 1s vif_tmo watchdog!
                mtvu->wait_for_irq_or_idle();
                poll_mtvu_irqs();
                ran = std::min<uint64_t>(rem, 64ULL);
                ee_state.cycle += ran;
            } else if (patches.is_verified() &&
                       ee_state.pc >= 0x0035CBD0u && ee_state.pc <= 0x0035CBE8u &&
                       ee_state.gpr[3].u32[0] == 0x00540000u &&
                       !ee_state.in_delay_slot &&
                       !ee_state.irq_pending &&
                       mem.read32(0x0053CF00u) != 0u) {
                // Deterministic fast-forward of verified SLUS_214.26 VBlank spin-wait loop
                // (0x0035CBD0: lw v0, -12544(v1); nop x4; bne v0, zero, 0x0035CBD0; nop)
                // If MTVU still has packets in flight, yield until VIF1/GS IRQ arrives or MTVU drains.
                if (mtvu_active && (mtvu->has_pending_work() || mtvu->has_pending_irq())) {
                    mtvu->wait_for_irq_or_idle();
                    poll_mtvu_irqs();
                    ran = std::min<uint64_t>(rem, 64ULL);
                    ee_state.cycle += ran;
                } else {
                    const bool fully_idle = kernel.only_current_thread_ready() && !dma_active;
                    ran = fully_idle ? std::min<uint64_t>(rem, next_ev) : slice;
                    ee_state.cycle += ran;
                }
            } else {
                const bool high_hz = mtgs_active && patches.is_high_hz_active() &&
                                     (mem.read32(0x0053CF04u) == 0u);
                ee_state.exit_requested = 0;
                cur_run_c0 = ee_state.cycle;
                if (high_hz) {
                    // K=8 virtual EE instruction throughput decoupled from 294.912 MHz COP0 Count
                    // so even peak Saint-Lo combat frames (~13.5M EE insns with Zero-Pop-In LOD0)
                    // take <5.8 ms guest clock (>170 FPS guest-clock headroom for 160 Hz targets!).
                    // count_scale_base/shift keep COP0 Count ($9) strictly monotonic during the slice,
                    // while the wall-clock-anchored flip clock locks real gameplay speed to exact 1.000x.
                    const uint64_t budget = slice * 8ULL;
                    ee_state.count_scale_base  = cur_run_c0;
                    ee_state.count_scale_shift = 3u;
                    const uint64_t insns_ran = ee_jit.is_enabled()
                                                   ? ee_jit.run(ee_state, static_cast<int64_t>(budget))
                                                   : ee_interp.run_cycles(ee_state, static_cast<int64_t>(budget));
                    ee_state.count_scale_shift = 0u;
                    total_ee_insns += insns_ran;
                    ran = std::max<uint64_t>(1ULL, insns_ran >> 3);
                    ee_state.cycle = cur_run_c0 + ran;
                } else {
                    ee_state.count_scale_shift = 0u;
                    if (ee_jit.is_enabled()) {
                        ran = ee_jit.run(ee_state, static_cast<int64_t>(slice));
                    } else {
                        ran = ee_interp.run_cycles(ee_state, static_cast<int64_t>(slice));
                    }
                    if (ran == 0) ran = 1;
                    total_ee_insns += ran;
                }
                cur_run_c0 = ee_state.cycle;
            }

            kernel.tick_timers(ran);
            iop.tick(ran);
            dmac.poll_stall();
            poll_mtvu_irqs();
            kernel.dispatch_interrupts(ee_state);
            kernel.schedule(ee_state);

            rem = (ran >= rem) ? 0 : (rem - ran);

            if (pending_high_hz_flip) {
                pending_high_hz_flip = false;
                if (!opt.headless) {
                    platform.poll_events();
                    if (platform.is_overlay_open() || platform.should_quit()) {
                        reset_high_hz_clock();
                        break;
                    }
                }
                const uint64_t guest_delta = (ee_state.cycle >= last_flip_guest_cyc)
                                                 ? (ee_state.cycle - last_flip_guest_cyc)
                                                 : 0ULL;
                uint64_t lag_cycles_to_add = 0ULL;
                double frame_wall_dt = 1.0 / 60.0;
                if (!opt.headless || opt.pace_headless) {
                    // When displaySyncEnabled=YES (pcfg.vsync) and target_hz >= display refresh, let
                    // CAMetalLayer + low-latency MTGS/MTVU pace natively without a competing spin-loop.
                    const bool use_sw_pacer = (opt.target_hz > 0) &&
                                              (opt.headless || disp_max_hz <= 0 || opt.target_hz < disp_max_hz);
                    if (use_sw_pacer) {
                        platform.pace_frame(opt.target_hz);
                    }
                    uint64_t now_ns = Platform::now_ns();
                    constexpr uint64_t kMaxStepLagNs  = 50'000'000ULL; // Cap single-flip guest step at 50 ms (20 FPS floor)
                    constexpr uint64_t kHitchResetNs  = 80'000'000ULL; // Re-anchor cleanly across OS/recorder stalls
                    constexpr uint64_t kMaxLeadWaitNs = 50'000'000ULL; // Safety bound on lead-clamp wait
                    constexpr uint64_t kMaxFlipLagCyc = (EE_CLOCK_HZ * 50ULL) / 1000ULL;

                    if (!clock_anchor_primed) {
                        const int nominal_hz = (opt.target_hz > 0)
                                                   ? ((!opt.headless && disp_max_hz > 0)
                                                          ? std::min(opt.target_hz, disp_max_hz)
                                                          : opt.target_hz)
                                                   : ((disp_max_hz > 0) ? disp_max_hz : 160);
                        frame_wall_dt          = 1.0 / static_cast<double>(std::max(30, nominal_hz));
                        clock_anchor_wall_ns   = now_ns;
                        clock_anchor_guest_cyc = ee_state.cycle + pending_carry_lag_cycles;
                        last_flip_wall_ns      = now_ns;
                        clock_anchor_primed    = true;
                        lag_cycles_to_add      = 0ULL;
                    } else {
                        const uint64_t wall_step_ns = (now_ns >= last_flip_wall_ns)
                                                          ? (now_ns - last_flip_wall_ns)
                                                          : 0ULL;
                        if (wall_step_ns > kHitchResetNs) {
                            // Advance anchor across stalls so catch-up never triggers post-hitch speed bursts
                            clock_anchor_wall_ns += (wall_step_ns - kMaxStepLagNs);
                        }
                        last_flip_wall_ns = now_ns;
                        frame_wall_dt     = std::clamp(static_cast<double>(wall_step_ns) * 1e-9, 0.001, 0.050);

                        const uint64_t eff_guest_cyc = ee_state.cycle + pending_carry_lag_cycles;
                        const uint64_t elapsed_ns    = (now_ns >= clock_anchor_wall_ns)
                                                           ? (now_ns - clock_anchor_wall_ns)
                                                           : 0ULL;
                        const uint64_t ideal_guest_cyc = clock_anchor_guest_cyc +
                            static_cast<uint64_t>((static_cast<__uint128_t>(elapsed_ns) * EE_CLOCK_HZ) / 1'000'000'000ULL);

                        if (eff_guest_cyc > ideal_guest_cyc) {
                            // EE + K=8 outran real wall time (e.g. queued MTVU/MTGS flips draining fast):
                            // wait until monotonic host wall time reaches eff_guest_cyc so guest time
                            // can NEVER exceed 1.000x real-time speed over any window!
                            const uint64_t lead_cyc = eff_guest_cyc - ideal_guest_cyc;
                            const uint64_t lead_ns  = std::min<uint64_t>(
                                kMaxLeadWaitNs,
                                static_cast<uint64_t>((static_cast<__uint128_t>(lead_cyc) * 1'000'000'000ULL) / EE_CLOCK_HZ));
                            const uint64_t target_wall_ns = now_ns + lead_ns;
                            if (lead_ns > 1'500'000ULL) {
                                std::this_thread::sleep_for(std::chrono::nanoseconds(lead_ns - 1'000'000ULL));
                            }
                            while ((now_ns = Platform::now_ns()) < target_wall_ns) {
                                __asm__ volatile("yield");
                            }
                            last_flip_wall_ns = now_ns;
                            lag_cycles_to_add = 0ULL;
                        } else {
                            const uint64_t raw_lag = ideal_guest_cyc - eff_guest_cyc;
                            if (raw_lag > kMaxFlipLagCyc) {
                                const uint64_t dropped_cyc = raw_lag - kMaxFlipLagCyc;
                                const uint64_t dropped_ns  = static_cast<uint64_t>(
                                    (static_cast<__uint128_t>(dropped_cyc) * 1'000'000'000ULL) / EE_CLOCK_HZ);
                                clock_anchor_wall_ns += dropped_ns;
                                lag_cycles_to_add     = kMaxFlipLagCyc;
                            } else {
                                lag_cycles_to_add = raw_lag;
                            }
                        }
                    }
                } else {
                    const int eff_hz = (opt.target_hz > 0) ? opt.target_hz : 160;
                    frame_wall_dt = 1.0 / static_cast<double>(eff_hz);
                    const uint64_t target_flip_cycles = EE_CLOCK_HZ / static_cast<uint64_t>(eff_hz);
                    lag_cycles_to_add = (target_flip_cycles > guest_delta)
                                            ? (target_flip_cycles - guest_delta)
                                            : 0ULL;
                }

                // Refresh DualShock 2 PADMAN EE DMA buffers natively at high-Hz flip cadence
                // (prevents 60 Hz VBlank staircase lag when panning/aiming with a controller).
                iop.refresh_pads();

                const float dt_s = static_cast<float>(std::clamp(frame_wall_dt, 0.001, 0.050));
                float mdx = 0.0f, mdy = 0.0f;
                platform.consume_mouse_delta(mdx, mdy);
                if (mdx != 0.0f || mdy != 0.0f) {
                    patches.inject_mouse(mdx, mdy, dt_s);
                }
                float plx = 0.0f, ply = 0.0f;
                platform.poll_controller_look(plx, ply);
                if (plx != 0.0f || ply != 0.0f) {
                    patches.inject_controller_look_boost(plx, ply, dt_s);
                }

                if (lag_cycles_to_add > 0ULL) {
                    const uint64_t step = std::min<uint64_t>(lag_cycles_to_add, rem);
                    if (step > 0ULL) {
                        ee_state.cycle += step;
                        kernel.tick_timers(step);
                        iop.tick(step);
                        dmac.poll_stall();
                        poll_mtvu_irqs();
                        kernel.dispatch_interrupts(ee_state);
                        kernel.schedule(ee_state);
                        rem -= step;
                    }
                    pending_carry_lag_cycles += (lag_cycles_to_add - step);
                }
                last_flip_guest_cyc = ee_state.cycle;
                if (opt.max_gs_frames > 0 && gs_frames_presented >= opt.max_gs_frames) break;
            }
        }
    };

    uint32_t last_drawable_w      = out_w;
    uint32_t last_drawable_h      = out_h;
    bool     last_paused          = false;
    bool     last_hud_open        = false;
    bool     controls_dirty       = false;
    double   controls_dirty_since = 0.0;

    auto flush_dirty_controls = [&](bool force) {
        if (!controls_dirty) return;
        const double now_s = Platform::now_sec();
        if (!force && (now_s - controls_dirty_since) < 0.35) return;
        controls_dirty = false;
        const ControlsConfig snap = platform.controls_config();
        if (!save_controls_file(opt.controls_file, snap)) {
            log_msg(LogLevel::Warn, "controls", "Failed to persist controls config to %s",
                    opt.controls_file.c_str());
            platform.set_overlay_status("Warning: could not write controls.conf");
        }
    };

    log_msg(LogLevel::Info, "boot",
            "Starting execution (%s, scale=%dx %ux%u, hz=%d, ee_jit=%d, vu_jit=%d, mtgs=%d, mtvu=%d)",
            opt.headless ? "headless" : "windowed", opt.scale, out_w, out_h,
            opt.target_hz, ee_jit.is_enabled() ? 1 : 0, vu_jit.is_enabled() ? 1 : 0,
            mtgs_active ? 1 : 0, mtvu_active ? 1 : 0);

    auto process_overlay_commands = [&]() {
        OverlayCommand ocmd{};
        while (platform.poll_overlay_command(ocmd)) {
            if (ocmd.kind == OverlayCmdKind::ControlsChanged) {
                const ControlsConfig updated = platform.controls_config();
                patches.update_input_settings(updated.mouse_sensitivity, updated.mouse_invert_y,
                                              updated.direct_mouse, updated.controller_sensitivity);
                patches.set_fov_deg(updated.fov_deg);
                platform.set_direct_mouse_viewangle(updated.direct_mouse && patches.is_verified());
                controls_dirty       = true;
                controls_dirty_since = Platform::now_sec();
            } else if (ocmd.kind == OverlayCmdKind::SaveSlot) {
                if (mtvu_active) {
                    // Drain MTVU and deliver pending VIF1/GS IRQs into EE INTC (I_STAT) before
                    // serializing so savestates never strand a VIF1-end IRQ (vif_done=0) on reload.
                    for (int pass = 0; pass < 32; ++pass) {
                        dmac.poll_stall();
                        mtvu->sync();
                        const bool had_irq = mtvu->has_pending_irq();
                        poll_mtvu_irqs();
                        if (!had_irq && !mtvu->has_pending_work()) break;
                        kernel.dispatch_interrupts(ee_state);
                        kernel.schedule(ee_state);
                        if (!mtvu->has_pending_work() && !mtvu->has_pending_irq()) break;
                    }
                    mtvu->sync();
                    poll_mtvu_irqs();
                }
                if (mtgs_active) mtgs->sync();
                Vif* prev_vif1    = machine.vif1;
                Gif* prev_gif     = machine.gif;
                GsSink* prev_sink = machine.gs_sink;
                Gs* prev_gs       = machine.gs;
                if (mtvu_active) {
                    machine.vif1 = &mtvu->real_vif1();
                }
                if (mtgs_active) {
                    machine.gif     = &mtgs->real_gif();
                    machine.gs_sink = &mtgs->real_gs();
                    machine.gs      = &mtgs->real_gs();
                }
                const Cod3GameProbe pr = patches.probe();
                std::string err;
                const bool ok = save_mgr.save_slot(ocmd.slot, machine, elf_info.crc32,
                                                   current_vblank, gs_frames_presented,
                                                   pr.current_level, err);
                machine.vif1    = prev_vif1;
                machine.gif     = prev_gif;
                machine.gs_sink = prev_sink;
                machine.gs      = prev_gs;

                const auto slots = save_mgr.list_slots();
                platform.set_save_slots(slots);
                if (ok) {
                    const auto& info = slots[static_cast<size_t>(std::clamp(ocmd.slot, 1, kNumSaveSlots) - 1)];
                    char msg[128];
                    std::snprintf(msg, sizeof(msg), "Saved Slot %02d (%.1f MB)",
                                  ocmd.slot, static_cast<double>(info.file_bytes) / (1024.0 * 1024.0));
                    platform.set_overlay_status(msg);
                    log_msg(LogLevel::Info, "savestate", "%s -> %s", msg, info.path.c_str());
                } else {
                    platform.set_overlay_status("Save failed: " + err);
                    log_msg(LogLevel::Warn, "savestate", "Save Slot %02d failed: %s", ocmd.slot, err.c_str());
                }
            } else if (ocmd.kind == OverlayCmdKind::LoadSlot) {
                if (mtvu_active) mtvu->sync();
                if (mtgs_active) mtgs->sync();
                Vif* prev_vif1    = machine.vif1;
                Gif* prev_gif     = machine.gif;
                GsSink* prev_sink = machine.gs_sink;
                Gs* prev_gs       = machine.gs;
                if (mtvu_active) {
                    machine.vif1 = &mtvu->real_vif1();
                }
                if (mtgs_active) {
                    machine.gif     = &mtgs->real_gif();
                    machine.gs_sink = &mtgs->real_gs();
                    machine.gs      = &mtgs->real_gs();
                }
                uint64_t loaded_vb = current_vblank;
                uint64_t loaded_gs = gs_frames_presented;
                std::string err;
                bool ok = false;
                if (platform.set_audio_quiesced(true)) {
                    ok = save_mgr.load_slot(ocmd.slot, machine, elf_info.crc32,
                                            loaded_vb, loaded_gs, err);
                } else {
                    err = "Audio callback did not quiesce before state load";
                }
                platform.set_audio_quiesced(false);
                machine.vif1    = prev_vif1;
                machine.gif     = prev_gif;
                machine.gs_sink = prev_sink;
                machine.gs      = prev_gs;

                if (ok) {
                    current_vblank      = loaded_vb;
                    gs_frames_presented = loaded_gs;
                    if (mtgs_active) {
                        mtgs->sync_proxies_after_load();
                    }
                    if (mtvu_active) {
                        mtvu->sync_proxies_after_load();
                        mtvu->present_flip();
                    } else if (mtgs_active) {
                        mtgs->present_flip();
                    } else {
                        gs.flush_draws();
                        renderer.present_frame(gs, gs.current_display_info());
                    }
                    last_flip_insns      = total_ee_insns;
                    last_flip_fbp        = UINT64_MAX;
                    last_flip_vblank     = current_vblank;
                    pending_high_hz_flip = false;
                    reset_high_hz_clock();

                    const ControlsConfig cur_ctrl = platform.controls_config();
                    patches.update_input_settings(cur_ctrl.mouse_sensitivity,
                                                  cur_ctrl.mouse_invert_y,
                                                  cur_ctrl.direct_mouse,
                                                  cur_ctrl.controller_sensitivity);
                    patches.set_fov_deg(cur_ctrl.fov_deg);
                    platform.set_direct_mouse_viewangle(cur_ctrl.direct_mouse && patches.is_verified());

                    char msg[96];
                    std::snprintf(msg, sizeof(msg), "Loaded Slot %02d (VBlank %llu)",
                                  ocmd.slot, static_cast<unsigned long long>(loaded_vb));
                    platform.set_overlay_status(msg);
                    log_msg(LogLevel::Info, "savestate", "%s", msg);
                    platform.set_overlay_open(false);
                } else {
                    platform.set_overlay_status("Load failed: " + err);
                    log_msg(LogLevel::Warn, "savestate", "Load Slot %02d failed: %s", ocmd.slot, err.c_str());
                }
            } else if (ocmd.kind == OverlayCmdKind::ClearSlot) {
                std::string err;
                const bool ok = save_mgr.clear_slot(ocmd.slot, err);
                platform.set_save_slots(save_mgr.list_slots());
                if (ok) {
                    char msg[64];
                    std::snprintf(msg, sizeof(msg), "Cleared Slot %02d", ocmd.slot);
                    platform.set_overlay_status(msg);
                } else {
                    platform.set_overlay_status("Clear failed: " + err);
                }
            }
        }
    };

    while (!platform.should_quit() && !g_signal_quit.load(std::memory_order_relaxed) && !ee_state.halted) {
        platform.poll_events();
        process_overlay_commands();

        if (!opt.headless) {
            const bool focused  = platform.is_focused();
            const bool hud_open = platform.is_overlay_open();
            if (last_hud_open && !hud_open) {
                flush_dirty_controls(true);
            }
            last_hud_open = hud_open;
            const bool paused   = !focused || hud_open;
            if (paused != last_paused) {
                last_paused = paused;
                if (mtvu_active) {
                    mtvu->push_set_paused(paused);
                } else if (mtgs_active) {
                    mtgs->push_set_paused(paused);
                } else {
                    renderer.set_paused(paused);
                }
            }
            if (paused) {
                flush_dirty_controls(false);
                if (opt.max_seconds > 0.0 && (Platform::now_sec() - t_start) >= opt.max_seconds) {
                    break;
                }
                platform.poll_events_wait(hud_open ? 0.008 : 0.033);
                process_overlay_commands();
                reset_high_hz_clock();
                if (opt.max_seconds > 0.0 && (Platform::now_sec() - t_start) >= opt.max_seconds) {
                    break;
                }
                continue;
            }
            flush_dirty_controls(false);
            uint32_t dw = 0, dh = 0;
            platform.get_drawable_size(dw, dh);
            if (dw > 0 && dh > 0 && (dw != last_drawable_w || dh != last_drawable_h)) {
                last_drawable_w = dw;
                last_drawable_h = dh;
                if (mtvu_active) {
                    mtvu->push_resize(dw, dh);
                } else if (mtgs_active) {
                    mtgs->push_resize(dw, dh);
                } else {
                    renderer.resize(dw, dh);
                }
            }
        }

        // VBlank Start (kernel.on_vblank_start() drives gs.vblank() + iop.on_vblank() + VBLANK_START INTC)
        current_vblank++;
        if (opt.bench_from_vb > 0 && !bench_started && current_vblank >= opt.bench_from_vb) {
            if (mtvu_active) mtvu->sync();
            if (mtgs_active) mtgs->sync();
            bench_started = true;
            bench_t0      = Platform::now_sec();
            bench_vb0     = current_vblank;
            bench_gs0     = gs_frames_presented;
            bench_ee_cyc0 = ee_state.cycle;
        }
        if (opt.log_level >= LogLevel::Debug) {
            log_msg(LogLevel::Debug, "vblank",
                    "vb=%llu pc=0x%08X ra=0x%08X tid=%d I_STAT=0x%04X I_MASK=0x%04X vb_cnt=%u vif_done=%u vif_rx=%u/%u vif_tmo=%u",
                    static_cast<unsigned long long>(current_vblank), ee_state.pc, ee_state.gpr[31].u32[0],
                    kernel.current_thread_id(),
                    kernel.read_intc_reg(0x1000F000u), kernel.read_intc_reg(0x1000F010u),
                    mem.read32(0x005426ECu),
                    mem.read32(0x0053EDD4u), mem.read32(0x0053EDECu), mem.read32(0x0053EDF0u), mem.read32(0x0053EDE4u));
        }
        const bool high_hz_suppress =
            mtgs_active && (last_flip_vblank > 0ULL) &&
            (current_vblank >= last_flip_vblank) &&
            (((current_vblank - last_flip_vblank) <= 8ULL) || (pending_carry_lag_cycles > 0ULL)) &&
            (patches.is_high_hz_active() || mem.read32(0x0053CF04u) == 0u);
        suppress_vblank_flip_count = high_hz_suppress;
        if (mtvu_active) {
            mtvu->set_suppress_vblank_present(high_hz_suppress);
        } else if (mtgs_active) {
            mtgs->set_suppress_vblank_present(high_hz_suppress);
        }
        kernel.on_vblank_start();
        patches.on_vblank(current_vblank);
        if (!high_hz_suppress) {
            reset_high_hz_clock();
            float mdx = 0.0f, mdy = 0.0f;
            platform.consume_mouse_delta(mdx, mdy);
            if (mdx != 0.0f || mdy != 0.0f) {
                patches.inject_mouse(mdx, mdy, 1.0f / 60.0f);
            }
            float plx = 0.0f, ply = 0.0f;
            platform.poll_controller_look(plx, ply);
            if (plx != 0.0f || ply != 0.0f) {
                patches.inject_controller_look_boost(plx, ply, 1.0f / 60.0f);
            }
        }
        // Simulate real PS2 EE INT0 pipeline propagation window (~16 EE cycles) so tight
        // I_STAT polling loops like Sony libgraph sceGsSyncV0 (0x0040D370) observe VBLANK_START
        // before the INTC dispatcher acknowledges I_STAT bit 2.
        if (!kernel.all_threads_waiting() && !ee_state.halted) {
            ee_state.irq_pending = 0;
            ee_state.exit_requested = 0;
            if (ee_jit.is_enabled()) {
                ee_jit.run(ee_state, 16);
            } else {
                ee_interp.run_cycles(ee_state, 16);
            }
        }
        poll_mtvu_irqs();
        kernel.dispatch_interrupts(ee_state);
        kernel.schedule(ee_state);

        // VBlank period (~20 scanlines)
        const uint64_t vblank_cycles = EE_CYCLES_PER_HBLANK * 20ULL;
        run_ee_span(vblank_cycles);

        // VBlank End
        kernel.on_vblank_end();
        poll_mtvu_irqs();
        kernel.dispatch_interrupts(ee_state);
        kernel.schedule(ee_state);

        // Active frame display (~242 scanlines)
        run_ee_span(EE_CYCLES_PER_FRAME - vblank_cycles);

        // In headless silent mode, still step SPU2 800 stereo frames/VBlank for audio telemetry
        if (!opt.enable_audio) {
            const size_t n = spu2.render_samples(audio_probe_buf.data(), 800u);
            spu2_probe_frames += n;
            for (size_t i = 0; i < n * 2; ++i) {
                const double a = std::fabs(static_cast<double>(audio_probe_buf[i]));
                if (a > spu2_peak_amp) spu2_peak_amp = a;
                if (bench_started && a > bench_spu2_peak) bench_spu2_peak = a;
            }
        }
        if (bench_started) {
            const RendererStats brs = renderer.stats();
            if (brs.last_gpu_ms > 0.0) {
                bench_gpu_ms_sum += brs.last_gpu_ms;
                bench_gpu_samples++;
            }
        }

        if (opt.show_stats && (current_vblank % 120ULL) == 0ULL) {
            const double sec = std::max(1e-6, Platform::now_sec() - t_start);
            const RendererStats srs = renderer.stats();
            log_msg(LogLevel::Info, "stats",
                    "vb=%llu gs=%llu (%.1f FPS) gpu=%.2f ms tex_hit=%llu tex_miss=%llu",
                    static_cast<unsigned long long>(current_vblank),
                    static_cast<unsigned long long>(gs_frames_presented),
                    static_cast<double>(gs_frames_presented) / sec,
                    srs.last_gpu_ms,
                    static_cast<unsigned long long>(srs.tex_cache_hits),
                    static_cast<unsigned long long>(srs.tex_cache_misses));
        }

        // Optional periodic PNG capture
        if (opt.capture_every > 0 && !opt.capture_dir.empty() &&
            (current_vblank % opt.capture_every) == 0) {
            if (mtvu_active) mtvu->sync();
            if (mtgs_active) mtgs->sync();
            char fname[64];
            std::snprintf(fname, sizeof(fname), "vblank_%06llu.png",
                          static_cast<unsigned long long>(current_vblank));
            const std::string out_path = (std::filesystem::path(opt.capture_dir) / fname).string();
            renderer.capture_png(out_path);
        }

        // In live/paced mode: keep PS2 VBlanks locked at 1.00x (<= 60 Hz) during boot/menus/FMVs/cutscenes
        // so game clock & 48 kHz audio stay exact 1.00x; high-Hz (>60 Hz) gameplay paces on DISPFB1 flips above.
        double now_s = 0.0;
        if (!high_hz_suppress && (!opt.headless || opt.pace_headless)) {
            const int vb_hz = (opt.target_hz > 0) ? std::min(opt.target_hz, 60) : 60;
            platform.pace_frame(vb_hz);
            now_s = Platform::now_sec();
            reset_high_hz_clock();
        }

        if (opt.max_vblanks > 0 && current_vblank >= opt.max_vblanks) break;
        if (opt.max_gs_frames > 0 && gs_frames_presented >= opt.max_gs_frames) break;
        if (opt.max_seconds > 0.0) {
            if (now_s == 0.0) now_s = Platform::now_sec();
            if ((now_s - t_start) >= opt.max_seconds) break;
        }
    }

    // Drain MTVU first (producer of MTGS), then MTGS before final capture/telemetry/shutdown
    if (mtvu_active) {
        mtvu->set_on_dispfb1_write(nullptr);
        machine.mtvu_sync_fn  = nullptr;
        machine.mtvu_sync_ctx = nullptr;
        mtvu->sync();
    }
    if (mtgs_active) {
        mtgs->set_on_dispfb1_write(nullptr);
        vu1_state->mtgs_ring = nullptr;
        mtgs->sync();
    }
    const double t_end_exec = Platform::now_sec();

    // Final capture if requested
    if (!opt.capture_png.empty()) {
        Gs& final_gs = mtgs_active ? mtgs->real_gs() : gs;
        final_gs.flush_draws();
        renderer.present_frame(final_gs, final_gs.current_display_info());
        if (renderer.capture_png(opt.capture_png)) {
            log_msg(LogLevel::Info, "capture", "Wrote PNG frame -> %s", opt.capture_png.c_str());
        } else {
            log_msg(LogLevel::Warn, "capture", "Failed to write PNG frame -> %s", opt.capture_png.c_str());
        }
    }

    if (mtvu_active) {
        mtvu->stop();
    }
    if (mtgs_active) {
        mtgs->stop();
    }

    // ------------------------------------------------------------------------
    // 5. Telemetry Summary
    // ------------------------------------------------------------------------
    const double total_sec = std::max(1e-6, t_end_exec - t_start);
    const EeStats& ees     = ee_jit.is_enabled() ? ee_jit.stats() : ee_interp.stats();
    VuStats vus            = vu_jit.stats();
    if (mtvu_active) {
        const VuStats& vu1s = mtvu->vu1_stats();
        vus.jit_compiles += vu1s.jit_compiles;
        vus.jit_hits     += vu1s.jit_hits;
        vus.interp_runs  += vu1s.interp_runs;
        vus.xgkicks      += vu1s.xgkicks;
        vus.compile_us   += vu1s.compile_us;
    }
    const RendererStats rs = renderer.stats();
    const Cod3GameProbe pr = patches.probe();
    const uint32_t frame_div = mem.read32(0x0053CF04u);
    const uint32_t frame_msec = mem.read32(0x00486D7Cu);
    const Gif& stats_gif   = mtgs_active ? mtgs->real_gif() : gif;
    const Gs&  stats_gs    = mtgs_active ? mtgs->real_gs() : gs;

    std::printf(
        "\n=== SiliconiumCOD3 Telemetry ===\n"
        "  Wall time       : %.3f s (mtgs=%d mtvu=%d)\n"
        "  VBlanks         : %llu (%.2f VBlanks/s)\n"
        "  GS frames       : %llu (%.2f FPS)\n"
        "  EE cycles       : %llu (%.2f MHz eff) | last PC=0x%08X | tid=%d\n"
        "  EE JIT          : blocks=%llu entries=%llu flushes=%llu fallbacks=%llu compile=%.2f ms (%zu KiB)\n"
        "  VU JIT          : compiles=%llu hits=%llu interp=%llu xgkicks=%llu compile=%.2f ms\n"
        "  GIF / GS        : tags=%llu qwords=%llu draws=%llu transfers=%llu\n"
        "  MetalGS         : scale=%dx (%ux%u) tex_hits=%llu tex_miss=%llu pso=%llu gpu=%.2f ms (scene=%.2f post=%.2f present=%.2f)\n"
        "  SPU2 Audio      : frames=%llu peak_amp=%.4f live_hz=%.1f\n"
        "  COD3 Probe      : verified=%d reached_main=%d level=%s div=%u msec=%u\n",
        total_sec, mtgs_active ? 1 : 0, mtvu_active ? 1 : 0,
        static_cast<unsigned long long>(current_vblank), static_cast<double>(current_vblank) / total_sec,
        static_cast<unsigned long long>(gs_frames_presented), static_cast<double>(gs_frames_presented) / total_sec,
        static_cast<unsigned long long>(ee_state.cycle), (static_cast<double>(ee_state.cycle) / total_sec) * 1e-6,
        ee_state.pc, kernel.current_thread_id(),
        static_cast<unsigned long long>(ees.jit_blocks_compiled),
        static_cast<unsigned long long>(ees.jit_entries),
        static_cast<unsigned long long>(ees.jit_cache_flushes),
        static_cast<unsigned long long>(ees.interp_fallbacks),
        static_cast<double>(ees.compile_us) * 1e-3, ees.jit_code_bytes / 1024u,
        static_cast<unsigned long long>(vus.jit_compiles),
        static_cast<unsigned long long>(vus.jit_hits),
        static_cast<unsigned long long>(vus.interp_runs),
        static_cast<unsigned long long>(vus.xgkicks),
        static_cast<double>(vus.compile_us) * 1e-3,
        static_cast<unsigned long long>(stats_gif.total_tags()),
        static_cast<unsigned long long>(stats_gif.total_qwords()),
        static_cast<unsigned long long>(stats_gs.draw_count()),
        static_cast<unsigned long long>(stats_gs.transfer_count()),
        opt.scale, out_w, out_h,
        static_cast<unsigned long long>(rs.tex_cache_hits),
        static_cast<unsigned long long>(rs.tex_cache_misses),
        static_cast<unsigned long long>(rs.pso_compiles),
        rs.last_gpu_ms, rs.pass_scene_ms, rs.pass_post_ms, rs.pass_present_ms,
        static_cast<unsigned long long>(opt.enable_audio ? spu2.total_frames_rendered() : spu2_probe_frames),
        spu2_peak_amp, platform.audio_output_hz(),
        pr.elf_verified ? 1 : 0, pr.reached_main ? 1 : 0,
        pr.current_level.empty() ? "unknown" : pr.current_level.c_str(),
        frame_div, frame_msec);
    if (bench_started && current_vblank > bench_vb0) {
        const double bsec = std::max(1e-6, t_end_exec - bench_t0);
        const uint64_t bvb = current_vblank - bench_vb0;
        const uint64_t bgs = gs_frames_presented - bench_gs0;
        const uint64_t bcy = ee_state.cycle - bench_ee_cyc0;
        const double avg_gpu = bench_gpu_samples ? (bench_gpu_ms_sum / static_cast<double>(bench_gpu_samples)) : 0.0;
        std::printf(
            "  Bench Window    : vb=%llu..%llu (%llu vb in %.3f s = %.2f VBlanks/s) | GS=%llu (%.2f FPS) | EE=%.2f MHz | avg_gpu=%.2f ms | win_audio_peak=%.4f\n",
            static_cast<unsigned long long>(bench_vb0), static_cast<unsigned long long>(current_vblank),
            static_cast<unsigned long long>(bvb), bsec, static_cast<double>(bvb) / bsec,
            static_cast<unsigned long long>(bgs), static_cast<double>(bgs) / bsec,
            (static_cast<double>(bcy) / bsec) * 1e-6, avg_gpu, bench_spu2_peak);
    }

    if (mtvu_active) {
        machine.vif1           = &vif1;
        vu1_state->machine_ptr = &machine;
        mtvu.reset();
    }
    if (mtgs_active) {
        machine.gif          = &gif;
        machine.gs_sink      = &gs;
        machine.gs           = &gs;
        vu1_state->gif_ptr   = &gif;
        vu1_state->mtgs_ring = nullptr;
        mtgs.reset();
    }
    flush_dirty_controls(true);
    platform.stop_audio();
    renderer.shutdown();
    platform.shutdown();
    ee_jit.shutdown();
    vu_jit.shutdown();
    mem.shutdown();
    return 0;
}
