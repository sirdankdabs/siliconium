#include "cod3/cod3_patches.hpp"
#include "cod3/ee_cpu.hpp"
#include "cod3/memory.hpp"
#include "cod3/platform.hpp"
#include "cod3/savestate.hpp"

#include <algorithm>
#include <cmath>
#include <cstring>

namespace cod3 {

namespace {

// Verified Call of Duty 3 (USA) SLUS_214.26 RAM addresses (disassembled directly from SLUS_214.26)
constexpr uint32_t kAddrBootLock        = 0x0050DA84u; // Boot frame-lock enable (1=lock 2, 0=lock 0)
constexpr uint32_t kAddrFrameDivisor    = 0x0053CF04u; // 2 = 30 fps, 1 = 60 fps, 0 = unlocked immediate flip
constexpr uint32_t kAddrFrameDivPending = 0x0053CF08u; // Pending frame-divisor mirror
constexpr uint32_t kAddrActiveAfmv      = 0x0053BA18u; // Pointer to active AFMV movie player (status +64 == 1 while playing)
constexpr uint32_t kAddrMainLoopHook    = 0x0035D220u; // sw storing frame divisor into 0x0053CF04

// Verified SLUS_214.26 CL_MouseMove / clientActive_t addresses (0x001740B4..0x001747E4)
constexpr uint32_t kAddrClsState        = 0x00495068u; // 2 == CA_ACTIVE (active gameplay)
constexpr uint32_t kAddrActiveClient    = 0x0048E5ECu; // Active client index (0..3)
constexpr uint32_t kAddrPausedBase      = 0x004A5CD0u; // uint32_t[4]: 0 when unpaused
constexpr uint32_t kAddrClientsBase     = 0x0048E600u; // clientActive_t[4]
constexpr uint32_t kClientStride        = 0x1C70u;     // sizeof(clientActive_t) == 7280
constexpr uint32_t kOffClientFlags      = 0x004Cu;     // bit 0x4000 = scripted camera/input lock
constexpr uint32_t kOffClientEFlags     = 0x00F0u;     // mask 0x00106000 = mounted turret/vehicle
constexpr uint32_t kOffClientPmType     = 0x0518u;     // 5 = dead/cutscene camera off
constexpr uint32_t kOffCgameSens        = 0x1640u;     // float cgameSensitivity (ADS / sniper scope zoom)
constexpr uint32_t kOffCgameMaxPitch    = 0x1644u;     // float cgameMaxPitchSpeed (deg/s; >0 on turrets/shellshock)
constexpr uint32_t kOffCgameMaxYaw      = 0x1648u;     // float cgameMaxYawSpeed (deg/s; >0 on turrets/shellshock)
constexpr uint32_t kOffViewPitch        = 0x1664u;     // float viewangles[PITCH] (deg, + = look down)
constexpr uint32_t kOffViewYaw          = 0x1668u;     // float viewangles[YAW]   (deg, - = turn right)

bool is_afmv_playing(Memory& mem) noexcept {
    const uint32_t afmv = mem.read32(kAddrActiveAfmv);
    if (afmv < 0x00100000u || afmv >= EE_RAM_SIZE - 512u || (afmv & 3u) != 0u) {
        return false;
    }
    return mem.read32(afmv + 64u) == 1u;
}

// Verified widescreen / ultrawide camera aspect floats passed to set_camera_aspect_ratio (0x00374500)
constexpr uint32_t kAddrAspect43        = 0x005851F0u; // 4:3 float (used at 0x00299B00)
constexpr uint32_t kAddrAspect169_A     = 0x005851F4u; // 16:9 float (used at 0x00299B0C)
constexpr uint32_t kAddrAspect169_B     = 0x0059E340u; // 16:9 float (used at 0x003727A0)

// Verified SLUS_214.26 R_RenderScene Hor+ frustum/portal cull & zero-pop-in LOD/draw-distance hooks
constexpr uint32_t kAddrRenderSceneHook  = 0x00299AB4u; // jal 0x002989A8 (0x0C0A626A), right before R_SetupFrustumPlanes
constexpr uint32_t kAddrRefdefFovX       = 0x004CC180u; // refdef.fov_x consumed by R_SetupFrustumPlanes (0x00298D78)
constexpr uint32_t kAddrRefdefFovY       = 0x004CC184u; // refdef.fov_y
constexpr uint32_t kAddrRefdefLodBias    = 0x004CC188u; // refdef.lod_bias (XModel LOD0 lock)
constexpr uint32_t kAddrRefdefLodScale   = 0x004CC18Cu; // refdef.lod_scale (XModel LOD0 lock)
constexpr uint32_t kAddrRefdefFovXCopy   = 0x004CC2BCu; // refdef.fov_x mirror
constexpr uint32_t kAddrLodDistScaleSq   = 0x004C0368u; // Master squared draw & LOD distance scale (SceneManager/Terrain/Entities)
constexpr uint32_t kAddrLodWrite1        = 0x00277460u; // swc1 $f1, 0x368(v0) (0xE4410368)
constexpr uint32_t kAddrLodWrite2        = 0x00277478u; // swc1 $f0, 0x368(v0) (0xE4400368)
constexpr uint32_t kAddrLodWrite3        = 0x00277480u; // swc1 $f31, 0x368(v0) (0xE45F0368)
constexpr uint32_t kAddrCvarRLodBiasPtr  = 0x004D8DF4u; // cvar_t* r_lodbias (+0x1C float value)
constexpr uint32_t kAddrCvarRLodScalePtr = 0x004D8DF8u; // cvar_t* r_lodscale (+0x1C float value)
constexpr uint32_t kAddrBspZfar          = 0x005C4DB8u; // g_bspZfar (CPU BSP cell far-cull; does not alter PS2 Z[15:8] depth-fog)
constexpr float    kZeroPopInLodScaleSq  = 0.0016f;     // 1 / 25^2 -> 25x linear draw & LOD0 distance (40m -> 1,000m; well past fog horizon)

// Verified SLUS_214.26 StreamManager Lazy LRU Eviction hook:
//   0x00257F8C (StreamManager::UpdateStreaming): skip eager FLT_MAX unload when slot->state != 8
//   so StreamHeap acts as a true lazy LRU cache (evicting unrequested chunks only when CanFitInStreamHeap fails).
//   Never alters StreamZoneManager active volumes so collision/floor chunks under the player always load immediately!
constexpr uint32_t kAddrStreamLruHook    = 0x00257F8Cu; // lui v0, 0x58 (before c.eq.s $f20, $f0 at 0x00257F94)
constexpr uint32_t kAddrStreamLruSkipTo  = 0x00257FACu; // sw $17, 0x350($16) -> CanFitInStreamHeap path
constexpr uint32_t kAddrStreamLruSig1    = 0x00257F94u; // 0x4600A032: c.eq.s $f20, $f0
constexpr uint32_t kAddrStreamLruSig2    = 0x00257FA4u; // 0x1000002B: b 0x00258054 (eager unload)

// Verified SLUS_214.26 skeletal animation keyframe-snap & dual-stick centering / deadzone addresses
constexpr uint32_t kAddrXAnimCalcSnap       = 0x00190034u; // 0x24080001 (addiu $8,$0,1) -> nop (keep smooth sub-frame interp)
constexpr uint32_t kAddrPs2SkelSnapStore    = 0x0038DAC8u; // 0xAFA8004C (sw $8,0x4c($sp)) -> sw $zero,0x4c($sp)
constexpr uint32_t kAddrPadAxisCenterX      = 0x00312630u; // 0x2442FF81 (addiu v0,v0,-127) -> -128 (exact DS2 center)
constexpr uint32_t kAddrPadAxisCenterY      = 0x00312644u; // 0x2442FF81 (addiu v0,v0,-127) -> -128 (exact DS2 center)
constexpr uint32_t kAddrCvarJoyThresholdPtr = 0x0048C2ECu; // cvar_t* joy_threshold (+0x1C float, +0x20 int32)

// Verified cg_fov cvar addresses in SLUS_214.26 (disassembled & verified via slot_02 EE RAM)
//   vmCvar_t cg_fov:  0x004C39C8 (+0x08 float value, +0x0C int32 integer)
//   cvar_t   cg_fov:  0x005B60C0 (+0x00 name ptr == 0x00518A90 "cg_fov", +0x1C float, +0x20 int32)
constexpr uint32_t kAddrCvarFov           = 0x004C39C8u;
constexpr uint32_t kAddrEngineCvarFov     = 0x005B60C0u;
constexpr uint32_t kAddrEngineCvarFovName = 0x00518A90u;
// Verified sv_mapname cvar_t* global (written at 0x0016D86C; cvar_t::string at +0x04)
constexpr uint32_t kAddrSvMapnamePtr      = 0x0048D460u;

std::string read_c_string(const Memory& mem, uint32_t va, size_t max_len = 63) {
    if (va < 0x00100000u || va >= EE_RAM_SIZE - max_len) return {};
    char buf[64] = {};
    const size_t n = std::min<size_t>(max_len, sizeof(buf) - 1u);
    mem.read_ram_bulk(va & EE_RAM_MASK, buf, n);
    buf[n] = '\0';
    for (size_t i = 0; i < n && buf[i] != '\0'; ++i) {
        const unsigned char c = static_cast<unsigned char>(buf[i]);
        if (c < 0x20u || c >= 0x7Fu) return {};
    }
    return std::string(buf);
}

} // namespace

Cod3Patches::Cod3Patches(Machine& m) : machine_(m) {}

void Cod3Patches::configure(const Cod3PatchConfig& cfg) {
    cfg_ = cfg;
    cfg_.target_fps             = (cfg_.target_fps <= 0) ? 0 : std::clamp(cfg_.target_fps, 30, 240);
    cfg_.aspect_ratio           = std::clamp(cfg_.aspect_ratio, 1.2f, 4.0f);
    cfg_.fov_scale              = std::clamp(cfg_.fov_scale, 0.5f, 2.0f);
    cfg_.fov_deg                = std::clamp(cfg_.fov_deg, 60.0f, 100.0f);
    cfg_.mouse_sensitivity      = std::clamp(cfg_.mouse_sensitivity, 0.05f, 10.0f);
    cfg_.controller_sensitivity = std::clamp(cfg_.controller_sensitivity, 0.25f, 3.0f);
}

void Cod3Patches::update_input_settings(float mouse_sens, bool invert_y, bool direct_mouse,
                                        float controller_sens) {
    cfg_.mouse_sensitivity      = std::clamp(mouse_sens, 0.05f, 10.0f);
    cfg_.invert_y               = invert_y;
    cfg_.enable_mouse_aim       = direct_mouse;
    cfg_.controller_sensitivity = std::clamp(controller_sens, 0.25f, 3.0f);
}

void Cod3Patches::set_fov_deg(float fov_deg) {
    if (!std::isfinite(fov_deg)) return;
    cfg_.fov_deg = std::clamp(fov_deg, 60.0f, 100.0f);
    apply_fov_cvar();
}

void Cod3Patches::save_state(StateWriter& w) const {
    w.write_u64(probe_.vblanks);
    w.write_u64(probe_.gs_frames);
    w.write_u32(probe_.last_pc);
    w.write_bool(probe_.reached_main);
    w.write_bool(probe_.in_gameplay);
    w.write_string(probe_.current_level);
}

bool Cod3Patches::load_state(StateReader& r) {
    probe_.vblanks      = r.read_u64();
    probe_.gs_frames    = r.read_u64();
    probe_.last_pc      = r.read_u32();
    probe_.reached_main = r.read_bool();
    probe_.in_gameplay  = r.read_bool();
    r.read_string(probe_.current_level, 128u);
    if (r.ok()) {
        apply_runtime_patches();
    }
    return r.ok();
}

void Cod3Patches::apply_runtime_patches() {
    if (!probe_.elf_verified || !machine_.mem) {
        return;
    }
    Memory& mem = *machine_.mem;

    // 1. Unlock smooth sub-frame 60–160+ FPS skeletal interpolation:
    //    COD3's XAnimCalc (0x00190034) sets snap flag ($8=1) whenever anim rate == 1.0f,
    //    forcing ps2skel (0x0038DAC8) to snap to 30 Hz integer keyframes instead of interpolating.
    if (cfg_.enable_fps_unlock) {
        if (mem.read32(kAddrXAnimCalcSnap) == 0x24080001u) {
            mem.write32(kAddrXAnimCalcSnap, 0x00000000u); // nop (preserves delay-slot move $8, $zero)
            mem.invalidate_code_range(0x00190030u, 8u);
        }
        if (mem.read32(kAddrPs2SkelSnapStore) == 0xAFA8004Cu) {
            mem.write32(kAddrPs2SkelSnapStore, 0xAFA0004Cu); // sw $zero, 0x4c($sp)
            mem.invalidate_code_range(0x0038DAC4u, 8u);
        }
    }

    // 2. True 360-degree radial analog sticks:
    //    Fix PS2 stick centering offset (-127 -> -128) and zero COD3's 31.25% per-axis axial cross
    //    deadzone (joy_threshold) so host radial deadzone & curve govern all 360 degrees cleanly.
    bool stick_code_patched = false;
    if (mem.read32(kAddrPadAxisCenterX) == 0x2442FF81u) {
        mem.write32(kAddrPadAxisCenterX, 0x2442FF80u);
        stick_code_patched = true;
    }
    if (mem.read32(kAddrPadAxisCenterY) == 0x2442FF81u) {
        mem.write32(kAddrPadAxisCenterY, 0x2442FF80u);
        stick_code_patched = true;
    }
    if (stick_code_patched) {
        mem.invalidate_code_range(0x00312628u, 0x28u);
    }

    const uint32_t jt = mem.read32(kAddrCvarJoyThresholdPtr);
    if (jt >= 0x00100000u && jt < EE_RAM_SIZE - 0x24u && (jt & 3u) == 0u) {
        if (mem.read32(jt + 0x1Cu) != 0u || mem.read32(jt + 0x20u) != 0u) {
            mem.write32(jt + 0x1Cu, 0u); // 0.0f float bits
            mem.write32(jt + 0x20u, 0u); // 0 int32 value
        }
    }
}

void Cod3Patches::apply_fov_cvar() {
    if (!probe_.elf_verified || !probe_.reached_main || !machine_.mem) {
        return;
    }
    Memory& mem = *machine_.mem;
    if (is_afmv_playing(mem)) {
        return; // Never override FMVs
    }
    if (probe_.in_gameplay) {
        const uint32_t client = mem.read32(kAddrActiveClient);
        if (client < 4u) {
            const uint32_t c = kAddrClientsBase + client * kClientStride;
            const uint32_t cflags = mem.read32(c + kOffClientFlags);
            if ((cflags & 0x4000u) != 0u) {
                return; // Preserve scripted cinematic camera FOV lerps
            }
        }
    }

    const float target_fov = std::clamp(cfg_.fov_deg, 60.0f, 100.0f);
    const uint32_t fbits   = f32_to_u32(target_fov);
    const uint32_t ibits   = static_cast<uint32_t>(std::lround(target_fov));

    if (mem.read32(kAddrCvarFov + 0x08u) != fbits ||
        mem.read32(kAddrCvarFov + 0x0Cu) != ibits) {
        mem.write32(kAddrCvarFov + 0x08u, fbits);
        mem.write32(kAddrCvarFov + 0x0Cu, ibits);
    }
    if (mem.read32(kAddrEngineCvarFov) == kAddrEngineCvarFovName) {
        if (mem.read32(kAddrEngineCvarFov + 0x1Cu) != fbits ||
            mem.read32(kAddrEngineCvarFov + 0x20u) != ibits) {
            mem.write32(kAddrEngineCvarFov + 0x1Cu, fbits);
            mem.write32(kAddrEngineCvarFov + 0x20u, ibits);
        }
    }
}

void Cod3Patches::on_elf_loaded(uint32_t elf_crc32, uint32_t entry_pc) {
    probe_ = Cod3GameProbe{};
    probe_.elf_crc32    = elf_crc32;
    probe_.last_pc      = entry_pc;
    probe_.elf_verified  = (elf_crc32 == COD3_USA_ELF_CRC32);
    has_unlock_sigs_      = false;
    has_mouse_sigs_       = false;
    has_zero_popin_sigs_  = false;
    has_stream_lru_sigs_  = false;

    if (!probe_.elf_verified) {
        log_msg(LogLevel::Warn, "patches",
                "ELF CRC32=0x%08X entry=0x%08X does not match SLUS_214.26; disabling COD3-specific hooks",
                elf_crc32, entry_pc);
        return;
    }

    bool has_scene_hook_sig = false;
    bool has_lod_write_sigs = false;
    if (machine_.mem) {
        has_unlock_sigs_ = (machine_.mem->read32(0x0035B7F4u) == 0x8CC3CF04u) &&
                           (machine_.mem->read32(0x002BDC7Cu) == 0x8C42DA84u);
        has_mouse_sigs_  = (machine_.mem->read32(0x001746B0u) == 0x8C425314u) &&
                           (machine_.mem->read32(0x00174770u) == 0xE4401668u);
        has_scene_hook_sig = (machine_.mem->read32(kAddrRenderSceneHook) == 0x0C0A626Au);
        has_lod_write_sigs = (machine_.mem->read32(kAddrLodWrite1) == 0xE4410368u) &&
                             (machine_.mem->read32(kAddrLodWrite2) == 0xE4400368u) &&
                             (machine_.mem->read32(kAddrLodWrite3) == 0xE45F0368u);
        has_zero_popin_sigs_  = has_scene_hook_sig && has_lod_write_sigs;
        has_stream_lru_sigs_  = (machine_.mem->read32(kAddrStreamLruSig1) == 0x4600A032u) &&
                                (machine_.mem->read32(kAddrStreamLruSig2) == 0x1000002Bu);
    }

    log_msg(LogLevel::Info, "patches",
            "Verified Call of Duty 3 (USA) SLUS_214.26 (CRC32=0x%08X) — target=%d Hz, aspect=%.3f, unlock=%s, high_hz=%d, mouse_sig=%d, zero_popin=%d, stream_lru=%d",
            elf_crc32, cfg_.target_fps, cfg_.aspect_ratio, cfg_.enable_fps_unlock ? "on" : "off",
            (cfg_.allow_high_hz_flip && has_unlock_sigs_) ? 1 : 0, has_mouse_sigs_ ? 1 : 0,
            (cfg_.enable_zero_popin && has_zero_popin_sigs_) ? 1 : 0,
            (cfg_.enable_zero_popin && has_stream_lru_sigs_) ? 1 : 0);

    // Patch camera aspect ratio floats (supports 16:9, 21:9, 32:9 ultrawide cleanly)
    if (cfg_.enable_ultrawide && machine_.mem && cfg_.aspect_ratio > 1.34f) {
        const uint32_t aspect_bits = f32_to_u32(cfg_.aspect_ratio);
        // Verify original 16:9 float (0x3FE38E39) before patching
        if (machine_.mem->read32(kAddrAspect169_A) == 0x3FE38E39u) {
            machine_.mem->write32(kAddrAspect169_A, aspect_bits);
            machine_.mem->write32(kAddrAspect43, aspect_bits);
        }
        if (machine_.mem->read32(kAddrAspect169_B) == 0x3FE38E39u) {
            machine_.mem->write32(kAddrAspect169_B, aspect_bits);
        }
        log_msg(LogLevel::Info, "patches", "Applied native aspect ratio %.4f to camera projection constants",
                cfg_.aspect_ratio);
    }

    // Zero-Pop-In: NOP per-frame g_lodDistScaleSq overwrites (0x00277460/78/80), lock 25x draw & LOD0 distance,
    // align Hor+ CPU frustum/portal cull FOV before R_SetupFrustumPlanes (0x00299AB4), lock XModel LOD0, and lift g_bspZfar.
    if (cfg_.enable_zero_popin && machine_.mem && has_lod_write_sigs) {
        machine_.mem->write32(kAddrLodWrite1, 0x00000000u);
        machine_.mem->write32(kAddrLodWrite2, 0x00000000u);
        machine_.mem->write32(kAddrLodWrite3, 0x00000000u);
        machine_.mem->invalidate_code_range(kAddrLodWrite1, 0x24u);
        machine_.mem->write32(kAddrLodDistScaleSq, f32_to_u32(kZeroPopInLodScaleSq));
    }
    if (has_scene_hook_sig && machine_.ee_interp) {
        machine_.ee_interp->register_pc_hook(
            kAddrRenderSceneHook,
            [](Machine& m, EeState&, uint32_t, void* user) -> bool {
                auto* self = static_cast<Cod3Patches*>(user);
                if (!self || !m.mem) return false;

                // 1. Align CPU frustum & BSP-portal culling horizontal FOV to Hor+ aspect (+2 deg AABB guard band)
                //    Always active whenever ultrawide or custom FOV is in use (even with --no-zero-popin).
                const bool custom_fov = std::fabs(self->cfg_.fov_deg - 65.0f) > 0.01f;
                const bool wide_aspect = self->cfg_.enable_ultrawide && self->cfg_.aspect_ratio > 1.34f;
                if (wide_aspect || custom_fov) {
                    const float fov_y = u32_to_f32(m.mem->read32(kAddrRefdefFovY));
                    if (std::isfinite(fov_y) && fov_y > 1.0f && fov_y < 170.0f) {
                        constexpr float kDegToHalfRad = 3.14159265358979323846f / 360.0f;
                        constexpr float kHalfRadToDeg = 360.0f / 3.14159265358979323846f;
                        const float eff_aspect = wide_aspect ? self->cfg_.aspect_ratio : (4.0f / 3.0f);
                        const float true_fov_x = std::min(
                            175.0f,
                            std::atan(std::tan(fov_y * kDegToHalfRad) * eff_aspect) * kHalfRadToDeg + 2.0f);
                        const uint32_t fov_x_bits = f32_to_u32(true_fov_x);
                        m.mem->write32(kAddrRefdefFovX, fov_x_bits);
                        m.mem->write32(kAddrRefdefFovXCopy, fov_x_bits);
                    }
                }

                if (self->cfg_.enable_zero_popin) {
                    // 2. Keep master 25x draw/LOD0 distance scale & XModel LOD0 locked across hip-fire and L1 ADS zoom
                    m.mem->write32(kAddrLodDistScaleSq, f32_to_u32(kZeroPopInLodScaleSq));
                    m.mem->write32(kAddrRefdefLodBias, f32_to_u32(-4.0f));
                    m.mem->write32(kAddrRefdefLodScale, f32_to_u32(0.05f));

                    auto set_cvar_float = [&](uint32_t ptr_addr, float val) {
                        const uint32_t cv = m.mem->read32(ptr_addr);
                        if (cv >= 0x00100000u && cv < EE_RAM_SIZE - 0x24u && (cv & 3u) == 0u) {
                            m.mem->write32(cv + 0x1Cu, f32_to_u32(val));
                        }
                    };
                    set_cvar_float(kAddrCvarRLodBiasPtr, -4.0f);
                    set_cvar_float(kAddrCvarRLodScalePtr, 0.05f);

                    // 3. Lift CPU BSP cell far-cull without altering nglSetPerspective zfar (preserves PS2 Z[15:8] depth-fog)
                    const float bsp_zfar = u32_to_f32(m.mem->read32(kAddrBspZfar));
                    if (std::isfinite(bsp_zfar) && bsp_zfar > 100.0f && bsp_zfar < 8192.0f) {
                        m.mem->write32(kAddrBspZfar, f32_to_u32(8192.0f));
                    }
                }

                return false; // Always execute original jal 0x002989A8
            },
            this);
        if (machine_.ee_jit) {
            machine_.ee_jit->notify_pc_hooks_changed();
        }
    }

    // StreamManager Lazy LRU Eviction (0x00257F8C): during active gameplay, never eagerly unload
    // a resident zone chunk (slot->state != 8) just because its priority became FLT_MAX; let
    // CanFitInStreamHeap (0x00257FE0) check free banks first and evict $18 lazily via c.olt.s (0x00258064)
    // only when a newly requested chunk genuinely needs its StreamHeap banks.
    if (cfg_.enable_zero_popin && has_stream_lru_sigs_ && machine_.ee_interp) {
        machine_.ee_interp->register_pc_hook(
            kAddrStreamLruHook,
            [](Machine& m, EeState& s, uint32_t, void* user) -> bool {
                auto* self = static_cast<Cod3Patches*>(user);
                if (!self || !self->cfg_.enable_zero_popin || !m.mem) return false;
                // Only defer unloads during active gameplay; level loads/teardowns run stock eager unload.
                if (m.mem->read32(kAddrClsState) != 2u) return false;

                const uint32_t smgr  = s.gpr[16].u32[0]; // $s0: StreamManager*
                const uint32_t evict = s.gpr[18].u32[0]; // $s2: lowest-priority loaded chunk*
                if (smgr < 0x00100000u || smgr >= EE_RAM_SIZE - 0x400u ||
                    evict < 0x00100000u || evict >= EE_RAM_SIZE - 0x40u) {
                    return false;
                }
                const uint32_t slot_idx = m.mem->read32(evict + 0x38u);
                if (slot_idx >= 192u) return false;
                const uint32_t slot_ptr = m.mem->read32(smgr + 0x30u + slot_idx * 4u);
                if (slot_ptr >= 0x00100000u && slot_ptr < EE_RAM_SIZE - 0x108u) {
                    const uint32_t slot_state = m.mem->read32(slot_ptr + 0x104u);
                    if (slot_state == 8u) {
                        return false; // Honor explicit forced teardown unload immediately
                    }
                }
                s.pc = kAddrStreamLruSkipTo;
                return true;
            },
            this);
        if (machine_.ee_jit) {
            machine_.ee_jit->notify_pc_hooks_changed();
        }
    }

    // Apply smooth skeletal animation & 360-degree radial stick runtime code patches
    apply_runtime_patches();

    // Hook frame-divisor store at 0x0035D220 to enforce 60 Hz or 1.00x high-Hz (>60 Hz) unlock while keeping FMVs/cutscenes safe
    if (cfg_.enable_fps_unlock && machine_.ee_interp) {
        machine_.ee_interp->register_pc_hook(
            kAddrMainLoopHook,
            [](Machine& m, EeState& s, uint32_t pc, void* user) -> bool {
                (void)pc;
                auto* self = static_cast<Cod3Patches*>(user);
                if (!self || !m.mem) return false;
                self->probe_.reached_main = true;
                if (is_afmv_playing(*m.mem)) {
                    m.mem->write32(kAddrFrameDivisor, 2u);
                    return false;
                }
                if (self->is_high_hz_active()) {
                    m.mem->write32(kAddrBootLock, 0u);
                    m.mem->write32(kAddrFrameDivisor, 0u);
                    m.mem->write32(kAddrFrameDivPending, 0u);
                    s.pc += 4u;
                    return true;
                }
                const uint32_t div = (self->cfg_.target_fps == 30) ? 2u : 1u;
                m.mem->write32(kAddrFrameDivisor, div);
                s.pc += 4u;
                return true;
            },
            this);
        if (machine_.ee_jit) {
            machine_.ee_jit->notify_pc_hooks_changed();
        }
    }
}

bool Cod3Patches::is_high_hz_active() const {
    if (!probe_.elf_verified || !has_unlock_sigs_ || !cfg_.enable_fps_unlock ||
        !cfg_.allow_high_hz_flip || !machine_.mem) {
        return false;
    }
    if (cfg_.target_fps > 0 && cfg_.target_fps <= 60) {
        return false;
    }
    if (machine_.mem->read32(kAddrClsState) != 2u) {
        return false; // Keep boot, title, menus, and profile keyboard at 60 Hz VBlank cadence
    }
    if (is_afmv_playing(*machine_.mem)) {
        return false;
    }
    return true;
}

void Cod3Patches::enforce_frame_divisor() {
    if (!probe_.elf_verified || !cfg_.enable_fps_unlock || !probe_.reached_main || !machine_.mem) {
        return;
    }
    const bool fmv_playing = is_afmv_playing(*machine_.mem);
    if (fmv_playing) {
        if (machine_.mem->read32(kAddrFrameDivisor) != 2u) {
            machine_.mem->write32(kAddrFrameDivisor, 2u);
        }
        return;
    }
    if (is_high_hz_active()) {
        if (machine_.mem->read32(kAddrBootLock) != 0u) {
            machine_.mem->write32(kAddrBootLock, 0u);
        }
        if (machine_.mem->read32(kAddrFrameDivisor) != 0u) {
            machine_.mem->write32(kAddrFrameDivisor, 0u);
            machine_.mem->write32(kAddrFrameDivPending, 0u);
        }
        return;
    }
    const uint32_t cur_div  = machine_.mem->read32(kAddrFrameDivisor);
    const uint32_t want_div = (cfg_.target_fps == 30) ? 2u : 1u;
    if (cur_div != want_div) {
        machine_.mem->write32(kAddrFrameDivisor, want_div);
        if (cur_div == 0u) {
            machine_.mem->write32(kAddrFrameDivPending, want_div);
        }
    }
}

bool Cod3Patches::inject_mouse(float dx, float dy, float dt_sec) {
    if (!probe_.elf_verified || !has_mouse_sigs_ || !cfg_.enable_mouse_aim || !machine_.mem) {
        return false;
    }
    if (!std::isfinite(dx) || !std::isfinite(dy) || (dx == 0.0f && dy == 0.0f)) {
        return false;
    }
    Memory& mem = *machine_.mem;
    if (mem.read32(kAddrClsState) != 2u) return false; // Active gameplay only (never menus/keyboard)
    const uint32_t client = mem.read32(kAddrActiveClient);
    if (client >= 4u) return false;
    if (mem.read32(kAddrPausedBase + client * 4u) != 0u) return false;
    if (is_afmv_playing(mem)) return false;

    const uint32_t c = kAddrClientsBase + client * kClientStride;
    if (mem.read32(c + kOffClientPmType) == 5u) return false; // Dead / cutscene camera off
    const uint32_t cflags = mem.read32(c + kOffClientFlags);
    const uint32_t eflags = mem.read32(c + kOffClientEFlags);
    if ((cflags & 0x4000u) != 0u && (eflags & 0x00106000u) == 0u) return false;

    const float cur_pitch = u32_to_f32(mem.read32(c + kOffViewPitch));
    const float cur_yaw   = u32_to_f32(mem.read32(c + kOffViewYaw));
    if (!std::isfinite(cur_pitch) || !std::isfinite(cur_yaw)) return false;

    float cg_sens = u32_to_f32(mem.read32(c + kOffCgameSens));
    if (!std::isfinite(cg_sens) || cg_sens <= 0.01f || cg_sens >= 8.0f) {
        cg_sens = 1.0f;
    }

    const float deg_per_count = 0.0352f * cfg_.mouse_sensitivity * cg_sens;
    float dyaw   = dx * deg_per_count;
    float dpitch = dy * deg_per_count * (cfg_.invert_y ? -1.0f : 1.0f);

    const float dt = std::clamp(dt_sec, 0.001f, 0.1f);
    const float cap_yaw   = u32_to_f32(mem.read32(c + kOffCgameMaxYaw));
    const float cap_pitch = u32_to_f32(mem.read32(c + kOffCgameMaxPitch));
    if (std::isfinite(cap_yaw) && cap_yaw > 0.0f) {
        const float lim = cap_yaw * dt;
        dyaw = std::clamp(dyaw, -lim, lim);
    }
    if (std::isfinite(cap_pitch) && cap_pitch > 0.0f) {
        const float lim = cap_pitch * dt;
        dpitch = std::clamp(dpitch, -lim, lim);
    }

    const float next_yaw   = cur_yaw - dyaw;
    float       next_pitch = cur_pitch + dpitch;
    if (std::fabs(cur_pitch) <= 89.0f) {
        next_pitch = std::clamp(next_pitch, -89.0f, 89.0f);
    }
    if (!std::isfinite(next_yaw) || !std::isfinite(next_pitch)) return false;

    mem.write32(c + kOffViewPitch, f32_to_u32(next_pitch));
    mem.write32(c + kOffViewYaw, f32_to_u32(next_yaw));
    return true;
}

bool Cod3Patches::inject_controller_look_boost(float rx_norm, float ry_norm, float dt_sec) {
    if (!probe_.elf_verified || !has_mouse_sigs_ || !machine_.mem) {
        return false;
    }
    const float extra = cfg_.controller_sensitivity - 1.0f;
    if (extra <= 0.001f) {
        return false;
    }
    if (!std::isfinite(rx_norm) || !std::isfinite(ry_norm) ||
        (std::fabs(rx_norm) < 1e-4f && std::fabs(ry_norm) < 1e-4f)) {
        return false;
    }
    Memory& mem = *machine_.mem;
    if (mem.read32(kAddrClsState) != 2u) return false; // Active gameplay only (never menus/keyboard)
    const uint32_t client = mem.read32(kAddrActiveClient);
    if (client >= 4u) return false;
    if (mem.read32(kAddrPausedBase + client * 4u) != 0u) return false;
    if (is_afmv_playing(mem)) return false;

    const uint32_t c = kAddrClientsBase + client * kClientStride;
    if (mem.read32(c + kOffClientPmType) == 5u) return false;
    const uint32_t cflags = mem.read32(c + kOffClientFlags);
    const uint32_t eflags = mem.read32(c + kOffClientEFlags);
    if ((cflags & 0x4000u) != 0u && (eflags & 0x00106000u) == 0u) return false;

    const float cur_pitch = u32_to_f32(mem.read32(c + kOffViewPitch));
    const float cur_yaw   = u32_to_f32(mem.read32(c + kOffViewYaw));
    if (!std::isfinite(cur_pitch) || !std::isfinite(cur_yaw)) return false;

    float cg_sens = u32_to_f32(mem.read32(c + kOffCgameSens));
    if (!std::isfinite(cg_sens) || cg_sens <= 0.01f || cg_sens >= 8.0f) {
        cg_sens = 1.0f;
    }

    const float dt     = std::clamp(dt_sec, 0.001f, 0.05f);
    const float nx     = std::clamp(rx_norm, -1.0f, 1.0f);
    const float ny     = std::clamp(ry_norm, -1.0f, 1.0f);
    // Match native COD3 PS2 turn speeds (~165 deg/s yaw, ~110 deg/s pitch) scaled by (sens - 1.0)
    float dyaw   = nx * (165.0f * extra) * cg_sens * dt;
    float dpitch = ny * (110.0f * extra) * cg_sens * dt;

    const float cap_yaw   = u32_to_f32(mem.read32(c + kOffCgameMaxYaw));
    const float cap_pitch = u32_to_f32(mem.read32(c + kOffCgameMaxPitch));
    if (std::isfinite(cap_yaw) && cap_yaw > 0.0f) {
        const float lim = cap_yaw * dt;
        dyaw = std::clamp(dyaw, -lim, lim);
    }
    if (std::isfinite(cap_pitch) && cap_pitch > 0.0f) {
        const float lim = cap_pitch * dt;
        dpitch = std::clamp(dpitch, -lim, lim);
    }

    const float next_yaw   = cur_yaw - dyaw;
    float       next_pitch = cur_pitch + dpitch;
    if (std::fabs(cur_pitch) <= 89.0f) {
        next_pitch = std::clamp(next_pitch, -89.0f, 89.0f);
    }
    if (!std::isfinite(next_yaw) || !std::isfinite(next_pitch)) return false;

    mem.write32(c + kOffViewPitch, f32_to_u32(next_pitch));
    mem.write32(c + kOffViewYaw, f32_to_u32(next_yaw));
    return true;
}

void Cod3Patches::on_frame_begin(uint64_t frame_index) {
    probe_.gs_frames = frame_index;
    if (machine_.ee_state) {
        probe_.last_pc = machine_.ee_state->pc;
        if (probe_.last_pc >= 0x00100100u && probe_.last_pc < 0x00418620u) {
            probe_.reached_main = true;
        }
    }

    if (!probe_.elf_verified || !machine_.mem) {
        return;
    }

    probe_.in_gameplay = (machine_.mem->read32(kAddrClsState) == 2u);
    apply_runtime_patches();
    enforce_frame_divisor();
    apply_fov_cvar();

    if (probe_.reached_main) {
        const uint32_t map_cvar = machine_.mem->read32(kAddrSvMapnamePtr);
        if (map_cvar >= 0x00100000u && map_cvar < EE_RAM_SIZE - 8u) {
            const uint32_t str_ptr = machine_.mem->read32(map_cvar + 4u);
            std::string lvl = read_c_string(*machine_.mem, str_ptr);
            if (!lvl.empty()) {
                probe_.current_level = std::move(lvl);
            }
        }
    }
}

void Cod3Patches::on_vblank(uint64_t vblank_index) {
    probe_.vblanks = vblank_index;
    if (machine_.ee_state) {
        probe_.last_pc = machine_.ee_state->pc;
    }
    if (probe_.elf_verified && machine_.mem) {
        probe_.in_gameplay = (machine_.mem->read32(kAddrClsState) == 2u);
        apply_runtime_patches();
        enforce_frame_divisor();
    }
}

Cod3GameProbe Cod3Patches::probe() const {
    return probe_;
}

} // namespace cod3
