#pragma once

#include "cod3/types.hpp"

#include <cstdint>
#include <string>

namespace cod3 {

class StateWriter;
class StateReader;

// ============================================================================
// Call of Duty 3 (USA, SLUS_214.26) Native Engine Enhancements
//   - Decoupled 160 Hz framerate unlock (60 Hz PS2 simulation + high-Hz render)
//   - Native raw mouse look + keyboard + DualShock 2 / GCController injection
//   - Ultrawide (21:9 / 32:9) camera projection / FOV & HUD safe-area hooks
//   - Runtime game-state probes (boot / title / profile / Saint-Lo gameplay)
// ============================================================================

struct Cod3PatchConfig {
    int   target_fps         = 160;
    float aspect_ratio       = 16.0f / 9.0f;
    float fov_scale          = 1.0f;
    float fov_deg            = 65.0f; // Base cg_fov degrees [60..100] (65 = 81 deg Hor+ @ 16:9)
    float mouse_sensitivity       = 1.0f;
    float controller_sensitivity  = 1.0f;
    bool  invert_y                = false;
    bool  enable_fps_unlock  = true;
    bool  allow_high_hz_flip = false; // Enables divisor=0 true 1.00x 120/160/240 Hz flip unlock in gameplay
    bool  enable_mouse_aim   = true;
    bool  enable_ultrawide   = true;
    bool  enable_zero_popin  = true;
    bool  auto_skip_movies   = false;
};

struct Cod3GameProbe {
    uint64_t    vblanks       = 0;
    uint64_t    gs_frames     = 0;
    uint32_t    last_pc       = 0;
    uint32_t    elf_crc32     = 0;
    bool        elf_verified  = false;
    bool        reached_main  = false;
    bool        in_gameplay   = false;
    std::string current_level;
};

class Cod3Patches {
public:
    explicit Cod3Patches(Machine& m);
    ~Cod3Patches() = default;

    void configure(const Cod3PatchConfig& cfg);
    void update_input_settings(float mouse_sens, bool invert_y, bool direct_mouse,
                               float controller_sens = 1.0f);
    void set_fov_deg(float fov_deg);
    const Cod3PatchConfig& config() const noexcept { return cfg_; }

    // Save state serialization
    void save_state(StateWriter& w) const;
    bool load_state(StateReader& r);

    // Called once SLUS_214.26 ELF is loaded into EE RAM
    void on_elf_loaded(uint32_t elf_crc32, uint32_t entry_pc);

    // Called each host render frame & each PS2 VBlank
    void on_frame_begin(uint64_t frame_index);
    void on_vblank(uint64_t vblank_index);

    // Direct 1:1 raw-mouse viewangle injection during active FPS gameplay
    bool inject_mouse(float dx, float dy, float dt_sec);

    // Extra turn-rate boost for controller sensitivity > 1.0x (safe gameplay-only guards)
    bool inject_controller_look_boost(float rx_norm, float ry_norm, float dt_sec);

    // True when divisor=0 1.00x high-refresh (>60 Hz / uncapped) flip unlock is active
    bool is_high_hz_active() const;

    Cod3GameProbe probe() const;
    bool          is_verified() const noexcept { return probe_.elf_verified; }

private:
    void apply_runtime_patches();
    void apply_fov_cvar();
    void enforce_frame_divisor();

    Machine&        machine_;
    Cod3PatchConfig cfg_{};
    Cod3GameProbe   probe_{};
    bool            has_unlock_sigs_      = false;
    bool            has_mouse_sigs_       = false;
    bool            has_zero_popin_sigs_  = false;
    bool            has_stream_lru_sigs_  = false;
};

} // namespace cod3
