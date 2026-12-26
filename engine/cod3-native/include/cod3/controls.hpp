#pragma once

#include <array>
#include <cstddef>
#include <cstdint>
#include <string>

namespace cod3 {

// ============================================================================
// Persistent Remappable Keyboard, Mouse & GameController Configuration
//   - Zero Cocoa/AppKit dependencies (usable in headless unit tests & CLI).
//   - Atomic symlink-safe persistence (--controls-file / controls.conf).
//   - Supports Modern FPS (L2/R2 ADS/Fire) & Classic PS2 (L1/R1 ADS/Fire).
// ============================================================================

inline constexpr uint16_t kUnboundKeyCode = 0xFFFFu;
inline constexpr float    kMinFovDeg      = 60.0f;
inline constexpr float    kMaxFovDeg      = 100.0f;
inline constexpr float    kDefaultFovDeg  = 65.0f;

enum class GameAction : uint8_t {
    MoveForward = 0,
    MoveBackward,
    MoveLeft,
    MoveRight,
    JumpConfirm,   // Ds2Btn::CROSS
    CrouchBack,    // Ds2Btn::CIRCLE
    Sprint,        // Ds2Btn::L3
    ReloadUse,     // Ds2Btn::SQUARE
    Melee,         // Ds2Btn::R3
    SmokeGrenade,  // Ds2Btn::L2 (Smoke / Flash Grenade)
    FragGrenade,   // Ds2Btn::R2 (Frag Grenade)
    SwitchWeapon,  // Ds2Btn::TRIANGLE
    AimDownSights, // Ds2Btn::L1
    Fire,          // Ds2Btn::R1
    Pause,         // Ds2Btn::START
    Objectives,    // Ds2Btn::SELECT
    DpadUp,        // Ds2Btn::UP
    DpadDown,      // Ds2Btn::DOWN
    DpadLeft,      // Ds2Btn::LEFT
    DpadRight,     // Ds2Btn::RIGHT
    Count
};

inline constexpr size_t kGameActionCount = static_cast<size_t>(GameAction::Count);

enum class GamepadButtonId : uint8_t {
    None = 0,
    Cross_A,
    Circle_B,
    Square_X,
    Triangle_Y,
    L1_LB,
    R1_RB,
    L2_LT,
    R2_RT,
    L3_LS,
    R3_RS,
    Menu_Start,
    Options_Select,
    DpadUp,
    DpadDown,
    DpadLeft,
    DpadRight,
    Count
};

enum class ControllerPreset : uint8_t {
    ModernFPS  = 0, // LT = ADS (L1), RT = Fire (R1), LB = Smoke/Flash (L2), RB = Frag (R2) [DEFAULT]
    ClassicPS2 = 1, // LB = ADS (L1), RB = Fire (R1), LT = Smoke/Flash (L2), RT = Frag (R2)
};

struct ControlsConfig {
    std::array<uint16_t, kGameActionCount>        key_bindings{};
    std::array<GamepadButtonId, kGameActionCount> pad_bindings{};
    ControllerPreset                              controller_preset  = ControllerPreset::ModernFPS;
    float                                         mouse_sensitivity  = 1.0f;
    bool                                          mouse_invert_y     = false;
    bool                                          direct_mouse       = true;
    float                                         deadzone                = 0.12f;
    float                                         controller_sensitivity  = 1.0f; // 0.25..3.00x
    bool                                          pad_invert_y            = false;
    bool                                          rumble             = true;
    float                                         fov_deg            = kDefaultFovDeg; // 60..100 deg (cg_fov 4:3 base)
    int                                           selected_save_slot = 1; // 1..10

    static ControlsConfig make_defaults();
    void reset_keyboard_defaults();
    void apply_controller_preset(ControllerPreset preset);
    void reset_all_defaults();
};

const char* action_display_name(GameAction a) noexcept;
const char* action_config_key(GameAction a) noexcept;
bool        action_is_keyboard_rebindable(GameAction a) noexcept;
bool        action_is_gamepad_rebindable(GameAction a) noexcept;
uint16_t    action_ds2_button_mask(GameAction a) noexcept;

const char* keycode_display_name(uint16_t keycode) noexcept;
const char* gamepad_button_display_name(GamepadButtonId btn) noexcept;
const char* gamepad_button_config_key(GamepadButtonId btn) noexcept;
GamepadButtonId parse_gamepad_button_key(const std::string& name) noexcept;

bool load_controls_file(const std::string& path, ControlsConfig& out);
bool save_controls_file(const std::string& path, const ControlsConfig& cfg);

} // namespace cod3
