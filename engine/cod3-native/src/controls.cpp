#include "cod3/controls.hpp"
#include "cod3/platform.hpp"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <filesystem>
#include <iomanip>
#include <locale>
#include <sstream>
#include <sys/stat.h>
#include <unistd.h>

namespace cod3 {

namespace {

std::string trim_copy(const std::string& s) {
    size_t b = 0;
    while (b < s.size() && std::isspace(static_cast<unsigned char>(s[b]))) ++b;
    size_t e = s.size();
    while (e > b && std::isspace(static_cast<unsigned char>(s[e - 1]))) --e;
    return s.substr(b, e - b);
}

bool parse_float_c_locale(const std::string& s, float& out) {
    std::istringstream iss(s);
    iss.imbue(std::locale::classic());
    double v = 0.0;
    iss >> v;
    if (!iss || !std::isfinite(v)) return false;
    out = static_cast<float>(v);
    return true;
}

bool parse_int_strict(const std::string& s, int& out) {
    if (s.empty()) return false;
    char* end = nullptr;
    const long v = std::strtol(s.c_str(), &end, 10);
    if (!end || *end != '\0') return false;
    if (v < -100000L || v > 100000L) return false;
    out = static_cast<int>(v);
    return true;
}

bool write_file_atomic_nofollow(const std::string& path, const std::string& content) {
    if (path.empty()) return false;
    std::error_code ec;
    const std::filesystem::path dst(path);
    if (dst.has_parent_path()) {
        std::filesystem::create_directories(dst.parent_path(), ec);
    }
    struct stat st{};
    if (lstat(path.c_str(), &st) == 0 && S_ISLNK(st.st_mode)) {
        return false; // Refuse to follow symlink destination
    }
    const std::string tmp = path + ".tmp." + std::to_string(static_cast<unsigned long>(getpid()));
    unlink(tmp.c_str());
    const int fd = open(tmp.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
    if (fd < 0) return false;

    const char* p = content.data();
    size_t rem = content.size();
    bool ok = true;
    while (rem > 0) {
        const ssize_t n = write(fd, p, rem);
        if (n <= 0) {
            ok = false;
            break;
        }
        p += n;
        rem -= static_cast<size_t>(n);
    }
    if (ok) {
        ok = (fsync(fd) == 0);
    }
    close(fd);
    if (!ok) {
        unlink(tmp.c_str());
        return false;
    }
    if (rename(tmp.c_str(), path.c_str()) != 0) {
        unlink(tmp.c_str());
        return false;
    }
    return true;
}

} // namespace

ControlsConfig ControlsConfig::make_defaults() {
    ControlsConfig c{};
    c.reset_all_defaults();
    return c;
}

void ControlsConfig::reset_keyboard_defaults() {
    key_bindings.fill(kUnboundKeyCode);
    key_bindings[static_cast<size_t>(GameAction::MoveForward)]  = 13u;  // W
    key_bindings[static_cast<size_t>(GameAction::MoveBackward)] = 1u;   // S
    key_bindings[static_cast<size_t>(GameAction::MoveLeft)]     = 0u;   // A
    key_bindings[static_cast<size_t>(GameAction::MoveRight)]    = 2u;   // D
    key_bindings[static_cast<size_t>(GameAction::JumpConfirm)]  = 49u;  // Space
    key_bindings[static_cast<size_t>(GameAction::CrouchBack)]   = 8u;   // C
    key_bindings[static_cast<size_t>(GameAction::Sprint)]       = 56u;  // Left Shift
    key_bindings[static_cast<size_t>(GameAction::ReloadUse)]    = 15u;  // R
    key_bindings[static_cast<size_t>(GameAction::Melee)]        = 3u;   // F
    key_bindings[static_cast<size_t>(GameAction::SmokeGrenade)] = 12u;  // Q (L2 Smoke / Flash)
    key_bindings[static_cast<size_t>(GameAction::FragGrenade)]  = 5u;   // G (R2 Frag Grenade)
    key_bindings[static_cast<size_t>(GameAction::SwitchWeapon)] = 18u;  // 1
    key_bindings[static_cast<size_t>(GameAction::Pause)]        = 53u;  // Escape
    key_bindings[static_cast<size_t>(GameAction::Objectives)]   = 48u;  // Tab
    key_bindings[static_cast<size_t>(GameAction::DpadUp)]       = 126u; // Up Arrow
    key_bindings[static_cast<size_t>(GameAction::DpadDown)]     = 125u; // Down Arrow
    key_bindings[static_cast<size_t>(GameAction::DpadLeft)]     = 123u; // Left Arrow
    key_bindings[static_cast<size_t>(GameAction::DpadRight)]    = 124u; // Right Arrow
}

void ControlsConfig::apply_controller_preset(ControllerPreset preset) {
    controller_preset = preset;
    pad_bindings.fill(GamepadButtonId::None);
    pad_bindings[static_cast<size_t>(GameAction::JumpConfirm)]  = GamepadButtonId::Cross_A;
    pad_bindings[static_cast<size_t>(GameAction::CrouchBack)]   = GamepadButtonId::Circle_B;
    pad_bindings[static_cast<size_t>(GameAction::ReloadUse)]    = GamepadButtonId::Square_X;
    pad_bindings[static_cast<size_t>(GameAction::SwitchWeapon)] = GamepadButtonId::Triangle_Y;
    pad_bindings[static_cast<size_t>(GameAction::Sprint)]       = GamepadButtonId::L3_LS;
    pad_bindings[static_cast<size_t>(GameAction::Melee)]        = GamepadButtonId::R3_RS;
    pad_bindings[static_cast<size_t>(GameAction::Pause)]        = GamepadButtonId::Menu_Start;
    pad_bindings[static_cast<size_t>(GameAction::Objectives)]   = GamepadButtonId::Options_Select;
    pad_bindings[static_cast<size_t>(GameAction::DpadUp)]       = GamepadButtonId::DpadUp;
    pad_bindings[static_cast<size_t>(GameAction::DpadDown)]     = GamepadButtonId::DpadDown;
    pad_bindings[static_cast<size_t>(GameAction::DpadLeft)]     = GamepadButtonId::DpadLeft;
    pad_bindings[static_cast<size_t>(GameAction::DpadRight)]    = GamepadButtonId::DpadRight;

    if (preset == ControllerPreset::ModernFPS) {
        pad_bindings[static_cast<size_t>(GameAction::AimDownSights)] = GamepadButtonId::L2_LT;
        pad_bindings[static_cast<size_t>(GameAction::Fire)]          = GamepadButtonId::R2_RT;
        pad_bindings[static_cast<size_t>(GameAction::SmokeGrenade)]  = GamepadButtonId::L1_LB;
        pad_bindings[static_cast<size_t>(GameAction::FragGrenade)]   = GamepadButtonId::R1_RB;
    } else {
        pad_bindings[static_cast<size_t>(GameAction::AimDownSights)] = GamepadButtonId::L1_LB;
        pad_bindings[static_cast<size_t>(GameAction::Fire)]          = GamepadButtonId::R1_RB;
        pad_bindings[static_cast<size_t>(GameAction::SmokeGrenade)]  = GamepadButtonId::L2_LT;
        pad_bindings[static_cast<size_t>(GameAction::FragGrenade)]   = GamepadButtonId::R2_RT;
    }
}

void ControlsConfig::reset_all_defaults() {
    reset_keyboard_defaults();
    apply_controller_preset(ControllerPreset::ModernFPS);
    mouse_sensitivity  = 1.0f;
    mouse_invert_y     = false;
    direct_mouse       = true;
    deadzone               = 0.12f;
    controller_sensitivity = 1.0f;
    pad_invert_y           = false;
    rumble             = true;
    fov_deg            = kDefaultFovDeg;
    selected_save_slot = 1;
}

const char* action_display_name(GameAction a) noexcept {
    switch (a) {
        case GameAction::MoveForward:   return "Move Forward";
        case GameAction::MoveBackward:  return "Move Backward";
        case GameAction::MoveLeft:      return "Move Left";
        case GameAction::MoveRight:     return "Move Right";
        case GameAction::JumpConfirm:   return "Jump / Confirm (Cross)";
        case GameAction::CrouchBack:    return "Crouch / Back (Circle)";
        case GameAction::Sprint:        return "Sprint (L3)";
        case GameAction::ReloadUse:     return "Reload / Use (Square)";
        case GameAction::Melee:         return "Melee (R3)";
        case GameAction::SmokeGrenade:  return "Smoke / Flash Grenade (L2)";
        case GameAction::FragGrenade:   return "Frag Grenade (R2)";
        case GameAction::SwitchWeapon:  return "Switch Weapon (Triangle)";
        case GameAction::AimDownSights: return "Aim Down Sights (L1)";
        case GameAction::Fire:          return "Fire Weapon (R1)";
        case GameAction::Pause:         return "Pause (Start)";
        case GameAction::Objectives:    return "Objectives (Select)";
        case GameAction::DpadUp:        return "D-Pad Up";
        case GameAction::DpadDown:      return "D-Pad Down";
        case GameAction::DpadLeft:      return "D-Pad Left";
        case GameAction::DpadRight:     return "D-Pad Right";
        default:                        return "Unknown";
    }
}

const char* action_config_key(GameAction a) noexcept {
    switch (a) {
        case GameAction::MoveForward:   return "move_forward";
        case GameAction::MoveBackward:  return "move_backward";
        case GameAction::MoveLeft:      return "move_left";
        case GameAction::MoveRight:     return "move_right";
        case GameAction::JumpConfirm:   return "jump_confirm";
        case GameAction::CrouchBack:    return "crouch_back";
        case GameAction::Sprint:        return "sprint";
        case GameAction::ReloadUse:     return "reload_use";
        case GameAction::Melee:         return "melee";
        case GameAction::FragGrenade:   return "frag_grenade";
        case GameAction::SmokeGrenade:  return "smoke_grenade";
        case GameAction::SwitchWeapon:  return "switch_weapon";
        case GameAction::AimDownSights: return "aim_down_sights";
        case GameAction::Fire:          return "fire";
        case GameAction::Pause:         return "pause";
        case GameAction::Objectives:    return "objectives";
        case GameAction::DpadUp:        return "dpad_up";
        case GameAction::DpadDown:      return "dpad_down";
        case GameAction::DpadLeft:      return "dpad_left";
        case GameAction::DpadRight:     return "dpad_right";
        default:                        return "";
    }
}

bool action_is_keyboard_rebindable(GameAction a) noexcept {
    return a != GameAction::AimDownSights && a != GameAction::Fire && a != GameAction::Count;
}

bool action_is_gamepad_rebindable(GameAction a) noexcept {
    return a != GameAction::MoveForward && a != GameAction::MoveBackward &&
           a != GameAction::MoveLeft && a != GameAction::MoveRight &&
           a != GameAction::Count;
}

uint16_t action_ds2_button_mask(GameAction a) noexcept {
    switch (a) {
        case GameAction::JumpConfirm:   return Ds2Btn::CROSS;
        case GameAction::CrouchBack:    return Ds2Btn::CIRCLE;
        case GameAction::Sprint:        return Ds2Btn::L3;
        case GameAction::ReloadUse:     return Ds2Btn::SQUARE;
        case GameAction::Melee:         return Ds2Btn::R3;
        case GameAction::SmokeGrenade:  return Ds2Btn::L2;
        case GameAction::FragGrenade:   return Ds2Btn::R2;
        case GameAction::SwitchWeapon:  return Ds2Btn::TRIANGLE;
        case GameAction::AimDownSights: return Ds2Btn::L1;
        case GameAction::Fire:          return Ds2Btn::R1;
        case GameAction::Pause:         return Ds2Btn::START;
        case GameAction::Objectives:    return Ds2Btn::SELECT;
        case GameAction::DpadUp:        return Ds2Btn::UP;
        case GameAction::DpadDown:      return Ds2Btn::DOWN;
        case GameAction::DpadLeft:      return Ds2Btn::LEFT;
        case GameAction::DpadRight:     return Ds2Btn::RIGHT;
        default:                        return 0u;
    }
}

const char* keycode_display_name(uint16_t kc) noexcept {
    if (kc == kUnboundKeyCode) return "Unbound";
    switch (kc) {
        case 0:   return "A";
        case 1:   return "S";
        case 2:   return "D";
        case 3:   return "F";
        case 4:   return "H";
        case 5:   return "G";
        case 6:   return "Z";
        case 7:   return "X";
        case 8:   return "C";
        case 9:   return "V";
        case 11:  return "B";
        case 12:  return "Q";
        case 13:  return "W";
        case 14:  return "E";
        case 15:  return "R";
        case 16:  return "Y";
        case 17:  return "T";
        case 18:  return "1";
        case 19:  return "2";
        case 20:  return "3";
        case 21:  return "4";
        case 22:  return "6";
        case 23:  return "5";
        case 24:  return "=";
        case 25:  return "9";
        case 26:  return "7";
        case 27:  return "-";
        case 28:  return "8";
        case 29:  return "0";
        case 30:  return "]";
        case 31:  return "O";
        case 32:  return "U";
        case 33:  return "[";
        case 34:  return "I";
        case 35:  return "P";
        case 36:  return "Return";
        case 37:  return "L";
        case 38:  return "J";
        case 39:  return "'";
        case 40:  return "K";
        case 41:  return ";";
        case 42:  return "\\";
        case 43:  return ",";
        case 44:  return "/";
        case 45:  return "N";
        case 46:  return "M";
        case 47:  return ".";
        case 48:  return "Tab";
        case 49:  return "Space";
        case 50:  return "`";
        case 51:  return "Delete";
        case 53:  return "Esc";
        case 56:  return "L-Shift";
        case 58:  return "Option";
        case 59:  return "Control";
        case 60:  return "R-Shift";
        case 65:  return "Num .";
        case 67:  return "Num *";
        case 69:  return "Num +";
        case 75:  return "Num /";
        case 76:  return "Enter";
        case 78:  return "Num -";
        case 82:  return "Num 0";
        case 83:  return "Num 1";
        case 84:  return "Num 2";
        case 85:  return "Num 3";
        case 86:  return "Num 4";
        case 87:  return "Num 5";
        case 88:  return "Num 6";
        case 89:  return "Num 7";
        case 91:  return "Num 8";
        case 92:  return "Num 9";
        case 96:  return "F5";
        case 97:  return "F6";
        case 98:  return "F7";
        case 99:  return "F3";
        case 100: return "F8";
        case 101: return "F9";
        case 103: return "F11";
        case 109: return "F10";
        case 111: return "F12";
        case 117: return "Fwd Del";
        case 118: return "F4";
        case 120: return "F2";
        case 122: return "F1";
        case 123: return "Left Arrow";
        case 124: return "Right Arrow";
        case 125: return "Down Arrow";
        case 126: return "Up Arrow";
        default:  return "Key";
    }
}

const char* gamepad_button_display_name(GamepadButtonId btn) noexcept {
    switch (btn) {
        case GamepadButtonId::None:           return "Unbound";
        case GamepadButtonId::Cross_A:        return "Cross / A";
        case GamepadButtonId::Circle_B:       return "Circle / B";
        case GamepadButtonId::Square_X:       return "Square / X";
        case GamepadButtonId::Triangle_Y:     return "Triangle / Y";
        case GamepadButtonId::L1_LB:          return "L1 / LB";
        case GamepadButtonId::R1_RB:          return "R1 / RB";
        case GamepadButtonId::L2_LT:          return "L2 / LT";
        case GamepadButtonId::R2_RT:          return "R2 / RT";
        case GamepadButtonId::L3_LS:          return "L3 / LS";
        case GamepadButtonId::R3_RS:          return "R3 / RS";
        case GamepadButtonId::Menu_Start:     return "Menu / Start";
        case GamepadButtonId::Options_Select: return "Options / Share";
        case GamepadButtonId::DpadUp:         return "D-Pad Up";
        case GamepadButtonId::DpadDown:       return "D-Pad Down";
        case GamepadButtonId::DpadLeft:       return "D-Pad Left";
        case GamepadButtonId::DpadRight:      return "D-Pad Right";
        default:                              return "Unbound";
    }
}

const char* gamepad_button_config_key(GamepadButtonId btn) noexcept {
    switch (btn) {
        case GamepadButtonId::None:           return "none";
        case GamepadButtonId::Cross_A:        return "cross_a";
        case GamepadButtonId::Circle_B:       return "circle_b";
        case GamepadButtonId::Square_X:       return "square_x";
        case GamepadButtonId::Triangle_Y:     return "triangle_y";
        case GamepadButtonId::L1_LB:          return "l1_lb";
        case GamepadButtonId::R1_RB:          return "r1_rb";
        case GamepadButtonId::L2_LT:          return "l2_lt";
        case GamepadButtonId::R2_RT:          return "r2_rt";
        case GamepadButtonId::L3_LS:          return "l3_ls";
        case GamepadButtonId::R3_RS:          return "r3_rs";
        case GamepadButtonId::Menu_Start:     return "menu_start";
        case GamepadButtonId::Options_Select: return "options_select";
        case GamepadButtonId::DpadUp:         return "dpad_up";
        case GamepadButtonId::DpadDown:       return "dpad_down";
        case GamepadButtonId::DpadLeft:       return "dpad_left";
        case GamepadButtonId::DpadRight:      return "dpad_right";
        default:                              return "none";
    }
}

GamepadButtonId parse_gamepad_button_key(const std::string& name) noexcept {
    for (size_t i = 0; i < static_cast<size_t>(GamepadButtonId::Count); ++i) {
        const auto id = static_cast<GamepadButtonId>(i);
        if (name == gamepad_button_config_key(id)) return id;
    }
    return GamepadButtonId::None;
}

bool load_controls_file(const std::string& path, ControlsConfig& out) {
    if (path.empty()) return false;
    const int fd = open(path.c_str(), O_RDONLY | O_NOFOLLOW);
    if (fd < 0) return false;
    struct stat st{};
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size <= 0 || st.st_size > 262144) {
        close(fd);
        return false;
    }
    std::string text(static_cast<size_t>(st.st_size), '\0');
    size_t got = 0;
    while (got < text.size()) {
        const ssize_t n = read(fd, text.data() + got, text.size() - got);
        if (n <= 0) break;
        got += static_cast<size_t>(n);
    }
    close(fd);
    text.resize(got);

    std::istringstream iss(text);
    std::string line;
    while (std::getline(iss, line)) {
        const std::string trimmed = trim_copy(line);
        if (trimmed.empty() || trimmed[0] == '#') continue;
        const size_t eq = trimmed.find('=');
        if (eq == std::string::npos) continue;
        const std::string k = trim_copy(trimmed.substr(0, eq));
        const std::string v = trim_copy(trimmed.substr(eq + 1));

        if (k == "controller_preset") {
            if (v == "modern") {
                out.apply_controller_preset(ControllerPreset::ModernFPS);
            } else if (v == "classic") {
                out.apply_controller_preset(ControllerPreset::ClassicPS2);
            }
        } else if (k == "mouse_sensitivity") {
            float fv = 1.0f;
            if (parse_float_c_locale(v, fv)) out.mouse_sensitivity = std::clamp(fv, 0.2f, 4.0f);
        } else if (k == "mouse_invert_y") {
            out.mouse_invert_y = (v == "1" || v == "true");
        } else if (k == "direct_mouse") {
            out.direct_mouse = (v == "1" || v == "true");
        } else if (k == "deadzone") {
            float fv = 0.12f;
            if (parse_float_c_locale(v, fv)) out.deadzone = std::clamp(fv, 0.0f, 0.45f);
        } else if (k == "controller_sensitivity") {
            float fv = 1.0f;
            if (parse_float_c_locale(v, fv)) out.controller_sensitivity = std::clamp(fv, 0.25f, 3.0f);
        } else if (k == "pad_invert_y") {
            out.pad_invert_y = (v == "1" || v == "true");
        } else if (k == "rumble") {
            out.rumble = (v == "1" || v == "true");
        } else if (k == "fov_deg") {
            float fv = kDefaultFovDeg;
            if (parse_float_c_locale(v, fv)) out.fov_deg = std::clamp(fv, kMinFovDeg, kMaxFovDeg);
        } else if (k == "selected_save_slot") {
            int slot = 1;
            if (parse_int_strict(v, slot)) out.selected_save_slot = std::clamp(slot, 1, 10);
        } else if (k.rfind("key.", 0) == 0) {
            const std::string ak = k.substr(4);
            for (size_t i = 0; i < kGameActionCount; ++i) {
                const auto act = static_cast<GameAction>(i);
                if (ak == action_config_key(act)) {
                    int code = -1;
                    out.key_bindings[i] = (parse_int_strict(v, code) && code >= 0 && code < 256)
                                              ? static_cast<uint16_t>(code)
                                              : kUnboundKeyCode;
                    break;
                }
            }
        } else if (k.rfind("pad.", 0) == 0) {
            const std::string ak = k.substr(4);
            for (size_t i = 0; i < kGameActionCount; ++i) {
                const auto act = static_cast<GameAction>(i);
                if (ak == action_config_key(act)) {
                    out.pad_bindings[i] = parse_gamepad_button_key(v);
                    break;
                }
            }
        }
    }
    return true;
}

bool save_controls_file(const std::string& path, const ControlsConfig& cfg) {
    std::ostringstream oss;
    oss.imbue(std::locale::classic());
    oss << std::fixed << std::setprecision(3);
    oss << "# SiliconiumCOD3 Controls Configuration\n";
    oss << "controller_preset=" << (cfg.controller_preset == ControllerPreset::ModernFPS ? "modern" : "classic") << "\n";
    oss << "mouse_sensitivity=" << std::clamp(cfg.mouse_sensitivity, 0.2f, 4.0f) << "\n";
    oss << "mouse_invert_y=" << (cfg.mouse_invert_y ? 1 : 0) << "\n";
    oss << "direct_mouse=" << (cfg.direct_mouse ? 1 : 0) << "\n";
    oss << "deadzone=" << std::clamp(cfg.deadzone, 0.0f, 0.45f) << "\n";
    oss << "controller_sensitivity=" << std::clamp(cfg.controller_sensitivity, 0.25f, 3.0f) << "\n";
    oss << "pad_invert_y=" << (cfg.pad_invert_y ? 1 : 0) << "\n";
    oss << "rumble=" << (cfg.rumble ? 1 : 0) << "\n";
    oss << "fov_deg=" << std::clamp(cfg.fov_deg, kMinFovDeg, kMaxFovDeg) << "\n";
    oss << "selected_save_slot=" << std::clamp(cfg.selected_save_slot, 1, 10) << "\n";

    for (size_t i = 0; i < kGameActionCount; ++i) {
        const auto act = static_cast<GameAction>(i);
        if (action_is_keyboard_rebindable(act)) {
            const int kc = (cfg.key_bindings[i] < 256u) ? static_cast<int>(cfg.key_bindings[i]) : -1;
            oss << "key." << action_config_key(act) << "=" << kc << "\n";
        }
    }
    for (size_t i = 0; i < kGameActionCount; ++i) {
        const auto act = static_cast<GameAction>(i);
        if (action_is_gamepad_rebindable(act)) {
            oss << "pad." << action_config_key(act) << "=" << gamepad_button_config_key(cfg.pad_bindings[i]) << "\n";
        }
    }
    return write_file_atomic_nofollow(path, oss.str());
}

} // namespace cod3
