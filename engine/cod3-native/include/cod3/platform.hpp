#pragma once

#include "cod3/controls.hpp"
#include "cod3/savestate.hpp"
#include "cod3/types.hpp"

#include <array>
#include <cstdint>
#include <memory>
#include <string>

namespace cod3 {

// ============================================================================
// DualShock 2 Input State & Native macOS Platform Abstraction
//   - Cocoa NSWindow + CAMetalLayer (strictly headless when cfg.headless=true)
//   - Fullscreen / Windowed / F11 toggle, Cmd+Tab focus pause/return
//   - Keyboard + Raw Mouse + GameController (GCController) -> DualShock 2 + aim
//   - CoreAudio 48 kHz stereo float output pulling from Spu2
//   - 160 Hz high-precision pacing / monotonic timestamps
// ============================================================================

namespace Ds2Btn {
    inline constexpr uint16_t SELECT   = 1u << 0;
    inline constexpr uint16_t L3       = 1u << 1;
    inline constexpr uint16_t R3       = 1u << 2;
    inline constexpr uint16_t START    = 1u << 3;
    inline constexpr uint16_t UP       = 1u << 4;
    inline constexpr uint16_t RIGHT    = 1u << 5;
    inline constexpr uint16_t DOWN     = 1u << 6;
    inline constexpr uint16_t LEFT     = 1u << 7;
    inline constexpr uint16_t L2       = 1u << 8;
    inline constexpr uint16_t R2       = 1u << 9;
    inline constexpr uint16_t L1       = 1u << 10;
    inline constexpr uint16_t R1       = 1u << 11;
    inline constexpr uint16_t TRIANGLE = 1u << 12;
    inline constexpr uint16_t CIRCLE   = 1u << 13;
    inline constexpr uint16_t CROSS    = 1u << 14;
    inline constexpr uint16_t SQUARE   = 1u << 15;
} // namespace Ds2Btn

struct PadState {
    uint16_t buttons          = 0;     // Active-high Ds2Btn bitmask
    uint8_t  lx               = 128;   // Left stick X (0=left, 128=center, 255=right)
    uint8_t  ly               = 128;   // Left stick Y (0=up,   128=center, 255=down)
    uint8_t  rx               = 128;   // Right stick X
    uint8_t  ry               = 128;   // Right stick Y
    uint8_t  pressure[12]     = {};    // Analog button pressure (R/L/U/D/Tri/Cir/X/Sq/L1/R1/L2/R2)
    float    mouse_dx         = 0.0f;  // Raw mouse X delta since last poll
    float    mouse_dy         = 0.0f;  // Raw mouse Y delta since last poll
    bool     mouse_buttons[5] = {};    // Left, Right, Middle, Side1, Side2
    bool     connected        = true;

    // PS2 PADMAN uses active-low 16-bit button bitmask (0 = pressed, 1 = released)
    uint16_t ps2_buttons_active_low() const noexcept {
        return static_cast<uint16_t>(~buttons);
    }
};

struct PlatformConfig {
    std::string title             = "Call of Duty 3 — Siliconium Native ARM64";
    uint32_t    width             = 1920;
    uint32_t    height            = 1080;
    int         target_hz         = 160;
    bool        headless          = true;  // Default headless: NEVER open windows unprompted!
    bool        fullscreen        = false;
    bool        vsync             = true;
    bool        enable_audio      = true;
    bool        enable_rumble     = true;
    float       mouse_sensitivity = 1.0f;
    float       deadzone          = 0.12f;
    bool        invert_y          = false;
    bool        direct_mouse      = true;
};

enum class OverlayCmdKind : uint8_t {
    None = 0,
    SaveSlot,
    LoadSlot,
    ClearSlot,
    ControlsChanged,
};

struct OverlayCommand {
    OverlayCmdKind kind = OverlayCmdKind::None;
    int            slot = 1; // 1..kNumSaveSlots
};

class Platform {
public:
    Platform();
    virtual ~Platform();

    Platform(const Platform&) = delete;
    Platform& operator=(const Platform&) = delete;

    virtual bool  init(const PlatformConfig& cfg);
    virtual void  shutdown();
    virtual void* metal_layer() const;

    virtual void poll_events();
    void         poll_events_wait(double timeout_sec);
    virtual bool should_quit() const;
    virtual bool is_focused() const;
    virtual bool is_fullscreen() const;
    virtual void toggle_fullscreen();
    virtual void get_drawable_size(uint32_t& w, uint32_t& h) const;
    virtual int  display_max_hz() const;

    // Input (port 0 / port 1 DualShock 2 + raw mouse)
    virtual PadState poll_pad(int port = 0);
    virtual void     consume_mouse_delta(float& dx, float& dy);
    virtual void     poll_controller_look(float& rx_norm, float& ry_norm) const;
    virtual void     set_direct_mouse_viewangle(bool enabled);
    virtual bool     is_mouse_captured() const;
    virtual void     inject_pad_state(int port, const PadState& st);
    virtual void     clear_injected_pad(int port);
    virtual void     set_rumble(int port, uint8_t small_motor, uint8_t large_motor);

    // F1 Pause & Settings Overlay (strictly no-op in headless mode) + remappable controls
    virtual void           set_controls_config(const ControlsConfig& cfg);
    virtual ControlsConfig controls_config() const;
    virtual void           set_controls_file_path(const std::string& path);
    virtual void           set_save_slots(const std::array<SaveSlotInfo, kNumSaveSlots>& slots);
    virtual void           set_overlay_status(const std::string& message);
    virtual bool           is_overlay_open() const;
    virtual void           set_overlay_open(bool open);
    virtual bool           poll_overlay_command(OverlayCommand& out);

    // CoreAudio 48 kHz SPU2 output
    virtual bool   start_audio(Spu2* spu2);
    virtual void   stop_audio();
    virtual bool   set_audio_quiesced(bool quiesced);
    virtual double audio_output_hz() const;

    // High-resolution monotonic clock & frame pacer
    static uint64_t now_ns() noexcept;
    static double   now_sec() noexcept;
    virtual void    pace_frame(int target_hz);

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

} // namespace cod3
