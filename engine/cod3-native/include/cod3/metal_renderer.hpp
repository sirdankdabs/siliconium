#pragma once

#include "cod3/gs.hpp"
#include "cod3/types.hpp"

#include <cstddef>
#include <cstdint>
#include <memory>
#include <string>
#include <vector>

namespace cod3 {

// ============================================================================
// Apple Silicon Hardware-First 4K / 160 Hz MetalGS Renderer
//   - Compiles embedded shaders.metal via Metal.framework newLibraryWithSource:
//     (ZERO Xcode / MetalToolchain runtime dependency) + caches PSOs on disk
//     using MTLBinaryArchive (< 5 ms warm startup).
//   - Retained MTLCommandBuffer for both scene (cb) and presentation (pcb).
//   - Persistent hardware MTLTexture cache keyed by TEXFLUSH epoch + VRAM page
//     generations, with 8x Anisotropic Filtering + min_lod_clamp(level) guards.
// ============================================================================

struct RendererConfig {
    int         scale         = 2;                // 1..6 (1=native, 2=2x, 4=1440p, 6=4K 3840x2160+)
    float       aspect_ratio  = 16.0f / 9.0f;     // Supports 4:3, 16:9, 21:9, 32:9 ultrawide
    int         anisotropy    = 8;                // 1..16 hardware anisotropic filtering
    int         target_hz     = 160;              // Target presentation refresh rate (60..240)
    bool        vsync         = true;
    bool        headless      = true;             // Offscreen rendering (no visible NSWindow)
    bool        fill_screen   = false;            // Fill full drawable (0, 0, dst_w, dst_h) without letterbox/pillarbox
    bool        sharpen       = false;            // Force 5-tap Catmull-Rom presentation filter
    bool        enable_metalfx = false;           // Enable Apple MTLFXSpatialScaler upscaling when upscaling to display
    uint32_t    output_width  = 1920;             // Drawable / offscreen target width
    uint32_t    output_height = 1080;             // Drawable / offscreen target height
    std::string cache_dir;                        // Directory for MTLBinaryArchive PSO cache
};

struct RendererStats {
    uint64_t frames_presented = 0;
    uint64_t draw_calls       = 0;
    uint64_t vertices         = 0;
    uint64_t tex_cache_hits   = 0;
    uint64_t tex_cache_misses = 0;
    uint64_t tex_uploads      = 0;
    uint64_t pso_compiles     = 0;
    double   last_gpu_ms      = 0.0;
    double   last_encode_ms   = 0.0;
    double   last_present_ms  = 0.0;
    double   pass_scene_ms    = 0.0;
    double   pass_post_ms     = 0.0;
    double   pass_present_ms  = 0.0;
    double   avg_fps          = 0.0;
};

class MetalRenderer {
public:
    MetalRenderer();
    virtual ~MetalRenderer();

    MetalRenderer(const MetalRenderer&) = delete;
    MetalRenderer& operator=(const MetalRenderer&) = delete;

    // ca_metal_layer: CAMetalLayer* when windowed, nullptr for headless offscreen mode
    virtual bool init(const RendererConfig& cfg, void* ca_metal_layer = nullptr);
    virtual void shutdown();
    virtual void resize(uint32_t width, uint32_t height);
    virtual void set_config(const RendererConfig& cfg);
    virtual const RendererConfig& config() const;
    virtual void set_metalfx(bool enabled);

    // Pause / focus-loss handling, safe retained HUD overlay, and save-state cache reset
    virtual void set_paused(bool paused);
    virtual void set_overlay_rgba(const uint32_t* pixels, uint32_t width, uint32_t height);
    virtual void invalidate_all_caches();

    // Notifications from Gs (VRAM writes, TEXFLUSH epoch boundaries, L->L blits, draw batches)
    virtual void on_vram_write(uint32_t byte_offset, uint32_t byte_len, uint64_t texflush_epoch);
    virtual void on_texflush(uint64_t new_epoch);
    virtual void on_local_to_local(uint32_t sbp, uint32_t sbw, GsPsm spsm, uint32_t sx, uint32_t sy,
                                   uint32_t dbp, uint32_t dbw, GsPsm dpsm, uint32_t dx, uint32_t dy,
                                   uint32_t w, uint32_t h);
    virtual void submit_draws(const Gs& gs, const GsDrawCall* calls, size_t call_count,
                              const GsVertex* verts, size_t vert_count);
    virtual void present_frame(const Gs& gs, const GsDisplayInfo& disp);

    // Offscreen / live frame capture & RGBA readback (used for M2/M3 PNG verification & tests)
    virtual bool capture_png(const std::string& path);
    virtual bool readback_rgba(std::vector<uint32_t>& out_rgba, uint32_t& out_w, uint32_t& out_h);

    virtual RendererStats stats() const;

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

} // namespace cod3
