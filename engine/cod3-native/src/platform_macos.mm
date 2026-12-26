#import <AudioToolbox/AudioToolbox.h>
#import <Cocoa/Cocoa.h>
#import <CoreFoundation/CoreFoundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreHaptics/CoreHaptics.h>
#import <GameController/GameController.h>
#import <QuartzCore/CAMetalLayer.h>
#import <dispatch/dispatch.h>

#include "cod3/controls.hpp"
#include "cod3/kernel_iop.hpp"
#include "cod3/platform.hpp"
#include "cod3/savestate.hpp"

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <deque>
#include <mach/mach_time.h>
#include <mutex>
#include <thread>

// ============================================================================
// Objective-C Window, View & Dark HUD Overlay Helpers (unused in headless mode)
// ============================================================================

@interface Cod3Window : NSWindow
@end

@implementation Cod3Window
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }
@end

@interface Cod3MetalView : NSView
@property (nonatomic, strong) CAMetalLayer* metalLayer;
@end

@implementation Cod3MetalView
- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        self.wantsLayer = YES;
        self.layerContentsRedrawPolicy = NSViewLayerContentsRedrawDuringViewResize;
    }
    return self;
}
- (CALayer*)makeBackingLayer {
    CAMetalLayer* layer = [CAMetalLayer layer];
    layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
    layer.framebufferOnly = NO;
    layer.displaySyncEnabled = YES;
    self.metalLayer = layer;
    return layer;
}
- (BOOL)acceptsFirstResponder { return YES; }
@end

@interface Cod3FlippedView : NSView
@end

@implementation Cod3FlippedView
- (BOOL)isFlipped { return YES; }
@end

@interface Cod3OverlayPanel : NSPanel
@end

@implementation Cod3OverlayPanel
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

@class Cod3OverlayController;

namespace cod3 {

static int ds2_pressure_index(uint16_t mask) noexcept {
    switch (mask) {
        case Ds2Btn::RIGHT:    return 0;
        case Ds2Btn::LEFT:     return 1;
        case Ds2Btn::UP:       return 2;
        case Ds2Btn::DOWN:     return 3;
        case Ds2Btn::TRIANGLE: return 4;
        case Ds2Btn::CIRCLE:   return 5;
        case Ds2Btn::CROSS:    return 6;
        case Ds2Btn::SQUARE:   return 7;
        case Ds2Btn::L1:       return 8;
        case Ds2Btn::R1:       return 9;
        case Ds2Btn::L2:       return 10;
        case Ds2Btn::R2:       return 11;
        default:               return -1;
    }
}

static bool is_key_bound_anywhere(const ControlsConfig& cfg, uint16_t kc) noexcept {
    for (size_t i = 0; i < kGameActionCount; ++i) {
        if (action_is_keyboard_rebindable(static_cast<GameAction>(i)) && cfg.key_bindings[i] == kc) {
            return true;
        }
    }
    return false;
}

static uint32_t read_gc_extended_pad(GCExtendedGamepad* pad, uint8_t& out_lt_p, uint8_t& out_rt_p,
                                     float trigger_thresh) noexcept {
    out_lt_p = 0u;
    out_rt_p = 0u;
    if (!pad) return 0u;
    uint32_t mask = 0u;
    auto set_bit = [&](GamepadButtonId id, bool pressed) {
        if (pressed) mask |= (1u << static_cast<uint32_t>(id));
    };
    set_bit(GamepadButtonId::Cross_A,        pad.buttonA.pressed);
    set_bit(GamepadButtonId::Circle_B,       pad.buttonB.pressed);
    set_bit(GamepadButtonId::Square_X,       pad.buttonX.pressed);
    set_bit(GamepadButtonId::Triangle_Y,     pad.buttonY.pressed);
    set_bit(GamepadButtonId::L1_LB,          pad.leftShoulder.pressed);
    set_bit(GamepadButtonId::R1_RB,          pad.rightShoulder.pressed);
    const float lt_val = pad.leftTrigger.value;
    const float rt_val = pad.rightTrigger.value;
    out_lt_p = static_cast<uint8_t>(std::clamp<int>(static_cast<int>(std::lround(lt_val * 255.0f)), 0, 255));
    out_rt_p = static_cast<uint8_t>(std::clamp<int>(static_cast<int>(std::lround(rt_val * 255.0f)), 0, 255));
    set_bit(GamepadButtonId::L2_LT,          lt_val > trigger_thresh);
    set_bit(GamepadButtonId::R2_RT,          rt_val > trigger_thresh);
    set_bit(GamepadButtonId::L3_LS,          pad.leftThumbstickButton && pad.leftThumbstickButton.pressed);
    set_bit(GamepadButtonId::R3_RS,          pad.rightThumbstickButton && pad.rightThumbstickButton.pressed);
    set_bit(GamepadButtonId::Menu_Start,     pad.buttonMenu.pressed);
    set_bit(GamepadButtonId::Options_Select, pad.buttonOptions && pad.buttonOptions.pressed);
    set_bit(GamepadButtonId::DpadUp,         pad.dpad.up.pressed);
    set_bit(GamepadButtonId::DpadDown,       pad.dpad.down.pressed);
    set_bit(GamepadButtonId::DpadLeft,       pad.dpad.left.pressed);
    set_bit(GamepadButtonId::DpadRight,      pad.dpad.right.pressed);
    return mask;
}

static bool is_reserved_hotkey(uint16_t kc) noexcept {
    // Reserve F1 (122), F2 (120), F5 (96), F9 (101), F11 (103) so user can never lock out the HUD
    return kc == 122u || kc == 120u || kc == 96u || kc == 101u || kc == 103u;
}

struct PlatformState {
    PlatformConfig cfg{};
    bool           initialized = false;

    // Cocoa live window state (strictly nil in headless mode)
    NSWindow*              window                 = nil;
    Cod3MetalView*         view                   = nil;
    id                     delegate               = nil;
    Cod3OverlayController* overlay_ctrl           = nil;
    id                     gc_connect_obs         = nil;
    id                     gc_disconnect_obs      = nil;
    id                     gcmouse_connect_obs    = nil;
    id                     gcmouse_disconnect_obs = nil;
    id                     gcmouse_current_obs    = nil;
    id                     app_resign_obs         = nil;
    id                     app_become_obs         = nil;
    NSRect                 saved_win_frame        = NSMakeRect(100, 100, 1280, 720);

    // High-priority GameController / GCMouse dispatch state (strictly nil in headless mode)
    dispatch_queue_t                  gc_queue            = nil;
    std::shared_ptr<std::atomic<bool>> gc_alive;
    bool                              gc_discovery_active = false;

    struct GcPadSnapshot {
        bool     valid            = false;
        float    lx               = 0.0f;
        float    ly               = 0.0f;
        float    rx               = 0.0f;
        float    ry               = 0.0f;
        uint8_t  lt_p             = 0u;
        uint8_t  rt_p             = 0u;
        uint32_t btn_mask         = 0u; // gameplay trigger threshold (0.15f)
        uint32_t rebind_mask      = 0u; // rebind trigger threshold (0.45f)
        uint64_t last_activity_ns = 0ULL;
    };
    std::mutex           gc_mtx;
    __weak GCController* active_gc_p1 = nil;
    GcPadSnapshot        gc_live_p1{};

    std::atomic<bool>     should_quit{false};
    std::atomic<bool>     focused{true};
    std::atomic<bool>     fullscreen{false};
    std::atomic<bool>     mouse_captured{false};
    std::atomic<bool>     overlay_open{false};
    std::atomic<bool>     overlay_needs_refresh{false};
    std::atomic<uint64_t> last_gcmouse_ns{0ULL};
    std::atomic<uint32_t> drawable_w{1920};
    std::atomic<uint32_t> drawable_h{1080};
    bool                  was_captured_before_overlay = false;

    static NSScreen* primary_screen() noexcept {
        NSArray<NSScreen*>* screens = [NSScreen screens];
        if (screens && screens.count > 0) {
            return screens[0];
        }
        return [NSScreen mainScreen];
    }

    void apply_presentation_options() noexcept {
        if (cfg.headless) return;
        const bool hide_chrome = fullscreen.load(std::memory_order_acquire) &&
                                 focused.load(std::memory_order_acquire);
        if (hide_chrome) {
            [NSApp setPresentationOptions:NSApplicationPresentationHideDock |
                                          NSApplicationPresentationHideMenuBar];
        } else {
            [NSApp setPresentationOptions:NSApplicationPresentationDefault];
        }
    }

    void sync_backing_metrics() noexcept {
        if (!view) return;
        NSRect backing = [view convertRectToBacking:view.bounds];
        const uint32_t w = std::max<uint32_t>(1u, static_cast<uint32_t>(backing.size.width));
        const uint32_t h = std::max<uint32_t>(1u, static_cast<uint32_t>(backing.size.height));
        drawable_w.store(w, std::memory_order_release);
        drawable_h.store(h, std::memory_order_release);
        if (view.metalLayer) {
            view.metalLayer.drawableSize = CGSizeMake(w, h);
            if (window) {
                view.metalLayer.contentsScale = window.backingScaleFactor;
            }
        }
    }

    // CoreHaptics per-port dual-motor rumble state (strictly unused in headless mode)
    struct HapticChannel {
        CHHapticEngine*                   engine   = nil;
        id<CHHapticAdvancedPatternPlayer> player   = nil;
        bool                              playing  = false;
        uint8_t                           last_val = 0;
        uint64_t                          last_ns  = 0;
        uint64_t                          start_ns = 0;
    };
    struct PortHaptics {
        __weak GCController* controller = nil;
        HapticChannel        large_ch{};
        HapticChannel        small_ch{};
        bool                 shared_locality = false;
    };
    std::mutex  haptics_mtx;
    PortHaptics haptics[2];

    static void stop_haptic_channel(HapticChannel& ch, bool teardown) noexcept {
        @autoreleasepool {
            NSError* err = nil;
            if (ch.player && ch.playing) {
                [ch.player stopAtTime:CHHapticTimeImmediate error:&err];
            }
            ch.playing  = false;
            ch.last_val = 0;
            ch.start_ns = 0;
            if (teardown) {
                ch.player = nil;
                if (ch.engine) {
                    [ch.engine stopWithCompletionHandler:nil];
                    ch.engine = nil;
                }
            }
        }
    }

    void stop_all_haptics(bool teardown) noexcept {
        std::lock_guard<std::mutex> lk(haptics_mtx);
        for (int p = 0; p < 2; ++p) {
            stop_haptic_channel(haptics[p].large_ch, teardown);
            stop_haptic_channel(haptics[p].small_ch, teardown);
            if (teardown) {
                haptics[p].controller      = nil;
                haptics[p].shared_locality = false;
            }
        }
    }

    static void update_haptic_channel(HapticChannel& ch, GCController* gc,
                                      GCHapticsLocality locality, float sharpness,
                                      uint8_t motor, uint64_t now_ns_val) noexcept {
        @autoreleasepool {
            NSError* err = nil;
            if (motor == 0u) {
                stop_haptic_channel(ch, false);
                return;
            }
            const bool pattern_expiring = !ch.playing ||
                                          (now_ns_val >= ch.start_ns && (now_ns_val - ch.start_ns) >= 4'000'000'000ULL);
            const bool need_refresh = pattern_expiring || motor != ch.last_val;
            if (!need_refresh) return;

            if (!ch.engine) {
                if (!gc.haptics) return;
                ch.engine = [gc.haptics createEngineWithLocality:locality];
                if (!ch.engine) return;
                ch.engine.autoShutdownEnabled = YES;
                if (![ch.engine startAndReturnError:&err]) {
                    ch.engine = nil;
                    return;
                }
            } else {
                [ch.engine startAndReturnError:&err];
            }

            const float intensity = std::clamp(static_cast<float>(motor) / 255.0f, 0.0f, 1.0f);
            if (!ch.player) {
                CHHapticEventParameter* p_int =
                    [[CHHapticEventParameter alloc] initWithParameterID:CHHapticEventParameterIDHapticIntensity
                                                                  value:1.0f];
                CHHapticEventParameter* p_shp =
                    [[CHHapticEventParameter alloc] initWithParameterID:CHHapticEventParameterIDHapticSharpness
                                                                  value:sharpness];
                CHHapticEvent* ev =
                    [[CHHapticEvent alloc] initWithEventType:CHHapticEventTypeHapticContinuous
                                                  parameters:@[p_int, p_shp]
                                                relativeTime:0.0
                                                    duration:5.0];
                CHHapticPattern* pat = [[CHHapticPattern alloc] initWithEvents:@[ev] parameters:@[] error:&err];
                if (!pat) return;
                ch.player = [ch.engine createAdvancedPlayerWithPattern:pat error:&err];
                if (!ch.player) return;
            }

            if (pattern_expiring) {
                if (![ch.player startAtTime:CHHapticTimeImmediate error:&err]) {
                    ch.playing  = false;
                    ch.start_ns = 0;
                    return;
                }
                ch.playing  = true;
                ch.start_ns = now_ns_val;
            }
            CHHapticDynamicParameter* dyn =
                [[CHHapticDynamicParameter alloc] initWithParameterID:CHHapticDynamicParameterIDHapticIntensityControl
                                                                value:intensity
                                                         relativeTime:0.0];
            [ch.player sendParameters:@[dyn] atTime:CHHapticTimeImmediate error:&err];
            ch.last_val = motor;
            ch.last_ns  = now_ns_val;
        }
    }

    static GcPadSnapshot snapshot_extended_pad(GCExtendedGamepad* pad) noexcept {
        GcPadSnapshot snap{};
        if (!pad) return snap;
        snap.valid = true;
        snap.lx = pad.leftThumbstick.xAxis.value;
        snap.ly = pad.leftThumbstick.yAxis.value;
        snap.rx = pad.rightThumbstick.xAxis.value;
        snap.ry = pad.rightThumbstick.yAxis.value;
        snap.btn_mask = read_gc_extended_pad(pad, snap.lt_p, snap.rt_p, 0.15f);
        uint8_t dummy_lt = 0u, dummy_rt = 0u;
        snap.rebind_mask = read_gc_extended_pad(pad, dummy_lt, dummy_rt, 0.45f);
        return snap;
    }

    static bool has_live_pad_activity(const GcPadSnapshot& snap) noexcept {
        return snap.valid &&
               (snap.btn_mask != 0u ||
                std::fabs(snap.lx) > 0.15f || std::fabs(snap.ly) > 0.15f ||
                std::fabs(snap.rx) > 0.15f || std::fabs(snap.ry) > 0.15f ||
                snap.lt_p > 38u || snap.rt_p > 38u);
    }

    void attach_controller(GCController* gc) noexcept {
        if (!gc || !gc_queue || !gc_alive) return;
        GCExtendedGamepad* pad = gc.extendedGamepad;
        if (gc.handlerQueue == gc_queue && (!pad || pad.valueChangedHandler != nil)) {
            return;
        }
        gc.handlerQueue = gc_queue;
        if (!pad) return;

        {
            bool upgraded = false;
            {
                std::lock_guard<std::mutex> lk(gc_mtx);
                GCController* cur = active_gc_p1;
                if (gc.haptics && cur && cur != gc && !cur.haptics && gc_live_p1.last_activity_ns == 0ULL) {
                    active_gc_p1 = gc;
                    gc_live_p1   = snapshot_extended_pad(pad);
                    upgraded     = true;
                }
            }
            if (upgraded) {
                overlay_needs_refresh.store(true, std::memory_order_release);
            }
        }

        std::shared_ptr<std::atomic<bool>> alive = gc_alive;
        PlatformState* self = this;
        __weak GCController* weak_gc = gc;
        pad.valueChangedHandler = ^(GCExtendedGamepad* gamepad, GCControllerElement* element) {
            (void)element;
            if (!alive || !alive->load(std::memory_order_acquire)) return;
            GCController* strong_gc = weak_gc;
            if (!strong_gc) return;
            GcPadSnapshot snap = PlatformState::snapshot_extended_pad(gamepad);
            const bool active_input = PlatformState::has_live_pad_activity(snap);
            if (active_input) {
                snap.last_activity_ns = Platform::now_ns();
            }
            bool promoted = false;
            {
                std::lock_guard<std::mutex> lk(self->gc_mtx);
                GCController* cur_p1 = self->active_gc_p1;
                if (active_input) {
                    if (cur_p1 != strong_gc) {
                        self->active_gc_p1 = strong_gc;
                        promoted = true;
                    }
                    self->gc_live_p1 = snap;
                } else if (cur_p1 == nil) {
                    self->active_gc_p1 = strong_gc;
                    self->gc_live_p1   = snap;
                    promoted = true;
                } else if (cur_p1 == strong_gc) {
                    snap.last_activity_ns = self->gc_live_p1.last_activity_ns;
                    self->gc_live_p1      = snap;
                }
            }
            if (promoted) {
                self->overlay_needs_refresh.store(true, std::memory_order_release);
            }
        };
    }

    void detach_controller(GCController* gc) noexcept {
        if (!gc) return;
        if (GCExtendedGamepad* pad = gc.extendedGamepad) {
            pad.valueChangedHandler = nil;
        }
        gc.handlerQueue = dispatch_get_main_queue();
        std::lock_guard<std::mutex> lk(gc_mtx);
        if (active_gc_p1 == gc) {
            active_gc_p1 = nil;
            gc_live_p1   = GcPadSnapshot{};
        }
    }

    GCController* select_controller_for_port(int port) noexcept {
        if (cfg.headless || port < 0 || port > 1) return nil;
        NSArray<GCController*>* ctrls = [GCController controllers];
        if (!ctrls || ctrls.count == 0) return nil;

        for (GCController* c in ctrls) {
            attach_controller(c);
        }

        // Resolve Port 0: prefer last-active controller, then [GCController current], then
        // a haptics-capable gamepad (DualShock 4 / DualSense / Xbox) over idle virtual pads.
        GCController* p0 = nil;
        {
            std::lock_guard<std::mutex> lk(gc_mtx);
            GCController* cur = active_gc_p1;
            if (cur && cur.extendedGamepad && [ctrls containsObject:cur]) {
                p0 = cur;
            }
        }
        if (!p0) {
            GCController* cur = [GCController current];
            if (cur && cur.extendedGamepad && [ctrls containsObject:cur]) {
                p0 = cur;
            }
        }
        if (!p0) {
            for (GCController* c in ctrls) {
                if (c.extendedGamepad && c.haptics) {
                    p0 = c;
                    break;
                }
            }
        }
        if (!p0) {
            for (GCController* c in ctrls) {
                if (c.extendedGamepad) {
                    p0 = c;
                    break;
                }
            }
        }

        if (port == 0) {
            if (p0) {
                std::lock_guard<std::mutex> lk(gc_mtx);
                if (active_gc_p1 != p0) {
                    active_gc_p1 = p0;
                    gc_live_p1   = snapshot_extended_pad(p0.extendedGamepad);
                }
            }
            return p0;
        }

        for (GCController* c in ctrls) {
            if (c != p0 && c.extendedGamepad) {
                return c;
            }
        }
        return nil;
    }

    void attach_mouse(GCMouse* mouse) noexcept {
        if (!mouse || !gc_queue || !gc_alive) return;
        GCMouseInput* mi = mouse.mouseInput;
        if (!mi) return;
        if (mouse.handlerQueue == gc_queue && mi.mouseMovedHandler != nil) {
            return;
        }
        mouse.handlerQueue = gc_queue;

        std::shared_ptr<std::atomic<bool>> alive = gc_alive;
        PlatformState* self = this;
        mi.mouseMovedHandler = ^(GCMouseInput* mouseInput, float deltaX, float deltaY) {
            (void)mouseInput;
            if (!alive || !alive->load(std::memory_order_acquire)) return;
            if (!self->mouse_captured.load(std::memory_order_acquire) ||
                !self->focused.load(std::memory_order_acquire) ||
                self->overlay_open.load(std::memory_order_acquire)) {
                return;
            }
            if (deltaX == 0.0f && deltaY == 0.0f) {
                return;
            }
            self->last_gcmouse_ns.store(Platform::now_ns(), std::memory_order_release);
            std::lock_guard<std::mutex> lk(self->input_mtx);
            self->mouse_dx_accum += static_cast<double>(deltaX);
            // GCDeviceCursor uses +Y = up; COD3 inject_mouse / DS2 expects +dy = look down.
            self->mouse_dy_accum += static_cast<double>(-deltaY);
        };
    }

    void detach_mouse(GCMouse* mouse) noexcept {
        if (!mouse) return;
        if (GCMouseInput* mi = mouse.mouseInput) {
            mi.mouseMovedHandler = nil;
        }
        mouse.handlerQueue = dispatch_get_main_queue();
    }

    void ensure_gc_mice_attached() noexcept {
        if (cfg.headless || !gc_queue || !gc_alive) return;
        for (GCMouse* m in [GCMouse mice]) {
            attach_mouse(m);
        }
        if (GCMouse* cur = [GCMouse current]) {
            attach_mouse(cur);
        }
    }

    void set_mouse_capture(bool capture) noexcept {
        if (cfg.headless) return;
        const bool prev = mouse_captured.exchange(capture, std::memory_order_acq_rel);
        if (prev == capture) return;
        // Keep NSEvent coalescing enabled for smooth fallback; physical mice also attach raw GCMouse.
        [NSEvent setMouseCoalescingEnabled:YES];
        last_gcmouse_ns.store(0ULL, std::memory_order_release);
        if (capture) {
            ensure_gc_mice_attached();
            if (window) {
                NSScreen* primary = primary_screen();
                const CGFloat primary_h = primary ? primary.frame.size.height : 0.0;
                if (primary_h > 0.0) {
                    const NSRect wf = window.frame;
                    const CGFloat cx = wf.origin.x + wf.size.width * 0.5;
                    const CGFloat cy = primary_h - (wf.origin.y + wf.size.height * 0.5);
                    CGWarpMouseCursorPosition(CGPointMake(cx, cy));
                }
            }
            CGAssociateMouseAndMouseCursorPosition(FALSE);
            [NSCursor hide];
            std::lock_guard<std::mutex> lk(input_mtx);
            mouse_dx_accum = 0.0;
            mouse_dy_accum = 0.0;
        } else {
            CGAssociateMouseAndMouseCursorPosition(TRUE);
            [NSCursor unhide];
            std::lock_guard<std::mutex> lk(input_mtx);
            mouse_dx_accum = 0.0;
            mouse_dy_accum = 0.0;
        }
    }

    // Input, remappable controls & overlay state
    std::mutex     input_mtx;
    bool           keys[256]            = {};
    double         mouse_dx_accum       = 0.0;
    double         mouse_dy_accum       = 0.0;
    bool           mouse_buttons[5]     = {};
    bool           swallow_capture_lmb  = false;
    bool           direct_viewangle     = false;
    int            scroll_weapon_frames = 0;
    bool           has_injected[2]      = {false, false};
    PadState       injected_pad[2]      = {};

    ControlsConfig                          controls_cfg       = ControlsConfig::make_defaults();
    std::string                             controls_file_path;
    std::array<SaveSlotInfo, kNumSaveSlots> save_slots{};
    std::string                             overlay_status     = "Paused — press F1 or Resume to continue";
    std::deque<OverlayCommand>              overlay_cmds;
    int                                     rebind_kb_action   = -1;
    int                                     rebind_pad_action  = -1;
    uint32_t                                rebind_pad_prev_mask = 0u;

    void clear_held_input_locked() noexcept {
        std::memset(keys, 0, sizeof(keys));
        std::memset(mouse_buttons, 0, sizeof(mouse_buttons));
        swallow_capture_lmb  = false;
        scroll_weapon_frames = 0;
        mouse_dx_accum       = 0.0;
        mouse_dy_accum       = 0.0;
    }

    void clear_held_input() noexcept {
        std::lock_guard<std::mutex> lk(input_mtx);
        clear_held_input_locked();
    }

    void push_overlay_cmd_locked(OverlayCmdKind kind, int slot = 1) {
        const int clamped_slot = std::clamp(slot, 1, kNumSaveSlots);
        if (kind == OverlayCmdKind::ControlsChanged) {
            // Coalesce continuous slider drag bursts into a single controls.conf fsync+rename
            for (auto& existing : overlay_cmds) {
                if (existing.kind == OverlayCmdKind::ControlsChanged) {
                    existing.slot = clamped_slot;
                    return;
                }
            }
        }
        OverlayCommand cmd{};
        cmd.kind = kind;
        cmd.slot = clamped_slot;
        overlay_cmds.push_back(cmd);
    }

    void sync_cfg_from_controls_locked() noexcept {
        cfg.mouse_sensitivity = controls_cfg.mouse_sensitivity;
        cfg.deadzone          = controls_cfg.deadzone;
        cfg.invert_y          = controls_cfg.mouse_invert_y;
        cfg.direct_mouse      = controls_cfg.direct_mouse;
        cfg.enable_rumble     = controls_cfg.rumble;
    }

    // CoreAudio 48 kHz stereo float output unit
    AudioUnit             audio_unit   = nullptr;
    Spu2*                 audio_spu2   = nullptr;
    std::atomic<bool>     audio_active{false};
    std::atomic<bool>     audio_quiesced{false};
    std::atomic<int>      audio_in_callback{0};
    std::atomic<uint64_t> audio_callbacks{0};
    std::atomic<uint64_t> audio_frames_out{0};
    uint64_t              audio_start_ns = 0;

    // Frame pacing timestamp
    uint64_t last_pace_ns = 0;

    static OSStatus audio_render_cb(void* inRefCon,
                                    AudioUnitRenderActionFlags* ioActionFlags,
                                    const AudioTimeStamp* inTimeStamp,
                                    UInt32 inBusNumber,
                                    UInt32 inNumberFrames,
                                    AudioBufferList* ioData) {
        (void)ioActionFlags;
        (void)inTimeStamp;
        (void)inBusNumber;
        auto* self = static_cast<PlatformState*>(inRefCon);
        if (!self || !ioData || ioData->mNumberBuffers == 0) {
            return noErr;
        }
        float* out = static_cast<float*>(ioData->mBuffers[0].mData);
        const size_t max_frames = static_cast<size_t>(ioData->mBuffers[0].mDataByteSize) / (2u * sizeof(float));
        const size_t frames = std::min<size_t>(static_cast<size_t>(inNumberFrames), max_frames);
        if (out && frames > 0) {
            self->audio_in_callback.fetch_add(1, std::memory_order_acq_rel);
            const bool active = self->audio_active.load(std::memory_order_acquire) &&
                                !self->audio_quiesced.load(std::memory_order_acquire) &&
                                (self->cfg.headless ||
                                 (self->focused.load(std::memory_order_acquire) &&
                                  !self->overlay_open.load(std::memory_order_acquire)));
            if (self->audio_spu2 && active) {
                const size_t got = self->audio_spu2->render_samples(out, frames);
                if (got < frames) {
                    std::memset(out + got * 2, 0, (frames - got) * 2 * sizeof(float));
                }
            } else {
                std::memset(out, 0, frames * 2 * sizeof(float));
            }
            self->audio_in_callback.fetch_sub(1, std::memory_order_acq_rel);
            self->audio_callbacks.fetch_add(1, std::memory_order_relaxed);
            self->audio_frames_out.fetch_add(frames, std::memory_order_relaxed);
        }
        return noErr;
    }
};

struct Platform::Impl : PlatformState {};

} // namespace cod3

// ============================================================================
// Native Dark HUD F1 Pause & Settings Overlay Controller (AppKit, live only)
// ============================================================================

@interface Cod3OverlayController : NSObject <NSWindowDelegate> {
@public
    cod3::PlatformState* state_;
    Cod3OverlayPanel*    panel_;
    NSSegmentedControl*  tab_seg_;
    NSView*              tab_views_[3];
    NSSlider*            fov_slider_;
    NSTextField*         fov_val_lbl_;
    NSTextField*         status_lbl_;

    // Tab 0: 10-slot save states
    NSButton*            slot_sel_btns_[cod3::kNumSaveSlots];
    NSTextField*         slot_info_lbls_[cod3::kNumSaveSlots];
    NSButton*            slot_load_btns_[cod3::kNumSaveSlots];
    NSButton*            slot_clear_btns_[cod3::kNumSaveSlots];

    // Tab 1: Keyboard & Mouse
    NSSlider*            sens_slider_;
    NSTextField*         sens_val_lbl_;
    NSButton*            kb_invert_chk_;
    NSButton*            direct_mouse_chk_;
    NSButton*            kb_bind_btns_[cod3::kGameActionCount];

    // Tab 2: Controller
    NSTextField*         pad_banner_lbl_;
    NSSegmentedControl*  preset_seg_;
    NSSlider*            pad_sens_slider_;
    NSTextField*         pad_sens_val_lbl_;
    NSSlider*            dz_slider_;
    NSTextField*         dz_val_lbl_;
    NSButton*            pad_invert_chk_;
    NSButton*            rumble_chk_;
    NSButton*            pad_bind_btns_[cod3::kGameActionCount];
}
- (instancetype)initWithState:(cod3::PlatformState*)state;
- (void)openOverlay;
- (void)closeOverlay;
- (void)centerOverGameWindow;
- (void)refreshAll;
- (void)teardown;
@end

static NSTextField* make_hud_label(NSRect frame, NSString* text, CGFloat pt_size,
                                   NSFontWeight weight, NSColor* color) {
    NSTextField* tf = [[NSTextField alloc] initWithFrame:frame];
    tf.stringValue = text ? text : @"";
    tf.editable = NO;
    tf.selectable = NO;
    tf.bezeled = NO;
    tf.drawsBackground = NO;
    tf.lineBreakMode = NSLineBreakByTruncatingTail;
    tf.font = [NSFont systemFontOfSize:pt_size weight:weight];
    tf.textColor = color ? color : [NSColor labelColor];
    return tf;
}

static NSButton* make_hud_button(NSRect frame, NSString* title, id target, SEL action, NSInteger tag) {
    NSButton* b = [[NSButton alloc] initWithFrame:frame];
    b.title = title;
    b.bezelStyle = NSBezelStylePush;
    b.controlSize = NSControlSizeSmall;
    b.font = [NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium];
    b.target = target;
    b.action = action;
    b.tag = tag;
    b.keyEquivalent = @"";
    return b;
}

static NSString* format_slot_summary(const cod3::SaveSlotInfo& s) {
    if (!s.occupied) {
        return @"Empty Slot";
    }
    char tbuf[32] = "Unknown Time";
    if (s.timestamp_unix > 0) {
        std::time_t tt = static_cast<std::time_t>(s.timestamp_unix);
        struct std::tm ltm{};
        if (localtime_r(&tt, &ltm) != nullptr) {
            std::strftime(tbuf, sizeof(tbuf), "%Y-%m-%d %H:%M", &ltm);
        }
    }
    char szbuf[32];
    const double mb = static_cast<double>(s.file_bytes) / (1024.0 * 1024.0);
    if (mb >= 1.0) {
        std::snprintf(szbuf, sizeof(szbuf), "%.1f MB", mb);
    } else {
        std::snprintf(szbuf, sizeof(szbuf), "%.0f KB", static_cast<double>(s.file_bytes) / 1024.0);
    }
    const char* lvl = s.level_name.empty() ? "COD3" : s.level_name.c_str();
    return [NSString stringWithFormat:@"%s  ·  %s  ·  %s", lvl, tbuf, szbuf];
}

static NSString* format_fov_readout(float fov_deg, double aspect) {
    const float clamped = std::clamp(fov_deg, cod3::kMinFovDeg, cod3::kMaxFovDeg);
    const int base_deg = static_cast<int>(std::lround(clamped));
    if (aspect > 0.5 && aspect <= 1.34) {
        return [NSString stringWithFormat:@"%d° (4:3)", base_deg];
    }
    const double eff_aspect = (aspect > 1.34) ? aspect : (16.0 / 9.0);
    constexpr double kDegToHalfRad = 3.14159265358979323846 / 360.0;
    constexpr double kHalfRadToDeg = 360.0 / 3.14159265358979323846;
    const double hor_deg = std::atan(std::tan(static_cast<double>(clamped) * kDegToHalfRad) *
                                     (0.75 * eff_aspect)) * kHalfRadToDeg;
    const int hor_i = static_cast<int>(std::lround(hor_deg));
    if (std::fabs(eff_aspect - (16.0 / 9.0)) < 0.05) {
        return [NSString stringWithFormat:@"%d° (16:9: %d°)", base_deg, hor_i];
    }
    return [NSString stringWithFormat:@"%d° (Hor+: %d°)", base_deg, hor_i];
}

@implementation Cod3OverlayController

- (instancetype)initWithState:(cod3::PlatformState*)state {
    self = [super init];
    if (!self) return nil;
    state_ = state;
    for (int i = 0; i < 3; ++i) tab_views_[i] = nil;
    for (int i = 0; i < cod3::kNumSaveSlots; ++i) {
        slot_sel_btns_[i]   = nil;
        slot_info_lbls_[i]  = nil;
        slot_load_btns_[i]  = nil;
        slot_clear_btns_[i] = nil;
    }
    for (size_t i = 0; i < cod3::kGameActionCount; ++i) {
        kb_bind_btns_[i]  = nil;
        pad_bind_btns_[i] = nil;
    }
    [self buildPanel];
    return self;
}

- (void)buildPanel {
    constexpr CGFloat kW = 680.0;
    constexpr CGFloat kH = 604.0;

    const NSUInteger mask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                            NSWindowStyleMaskFullSizeContentView;
    panel_ = [[Cod3OverlayPanel alloc] initWithContentRect:NSMakeRect(0, 0, kW, kH)
                                                 styleMask:mask
                                                   backing:NSBackingStoreBuffered
                                                     defer:NO];
    [panel_ setReleasedWhenClosed:NO];
    panel_.delegate = self;
    panel_.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    panel_.titlebarAppearsTransparent = YES;
    panel_.titleVisibility = NSWindowTitleHidden;
    panel_.movableByWindowBackground = YES;
    panel_.hidesOnDeactivate = YES;
    panel_.backgroundColor = [NSColor clearColor];
    panel_.opaque = NO;
    panel_.hasShadow = YES;
    panel_.level = NSFloatingWindowLevel;
    panel_.collectionBehavior = NSWindowCollectionBehaviorMoveToActiveSpace |
                                NSWindowCollectionBehaviorFullScreenAuxiliary;

    NSVisualEffectView* bg = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, kW, kH)];
    bg.material = NSVisualEffectMaterialHUDWindow;
    bg.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    bg.state = NSVisualEffectStateActive;
    bg.wantsLayer = YES;
    bg.layer.cornerRadius = 14.0;
    bg.layer.masksToBounds = YES;
    bg.layer.borderWidth = 1.0;
    bg.layer.borderColor = [[NSColor colorWithWhite:1.0 alpha:0.14] CGColor];
    panel_.contentView = bg;

    // Header
    NSTextField* title = make_hud_label(NSMakeRect(22, kH - 42, kW - 44, 22),
                                        @"Call of Duty 3 — Pause & Settings",
                                        15.5, NSFontWeightSemibold, [NSColor whiteColor]);
    [bg addSubview:title];

    NSTextField* sub = make_hud_label(
        NSMakeRect(22, kH - 60, kW - 44, 16),
        @"F1 Pause/Resume  ·  F2 Mouse Lock  ·  F5 Quick Save  ·  F9 Quick Load  ·  F11 Fullscreen",
        11.0, NSFontWeightRegular, [NSColor secondaryLabelColor]);
    [bg addSubview:sub];

    // 3-tab segmented switcher
    tab_seg_ = [NSSegmentedControl segmentedControlWithLabels:@[@"Save States", @"Keyboard & Mouse", @"Controller"]
                                                 trackingMode:NSSegmentSwitchTrackingSelectOne
                                                       target:self
                                                       action:@selector(onTabChanged:)];
    tab_seg_.frame = NSMakeRect(22, kH - 96, kW - 44, 26);
    tab_seg_.segmentStyle = NSSegmentStyleRounded;
    tab_seg_.selectedSegment = 0;
    [bg addSubview:tab_seg_];

    // Persistent Camera FOV bar (visible across Save States, Keyboard & Mouse, and Controller tabs)
    const CGFloat bar_w = kW - 44;
    NSView* fov_card = [[NSView alloc] initWithFrame:NSMakeRect(22, kH - 140, bar_w, 36)];
    fov_card.wantsLayer = YES;
    fov_card.layer.cornerRadius = 8.0;
    fov_card.layer.backgroundColor = [[NSColor colorWithWhite:1.0 alpha:0.055] CGColor];
    [bg addSubview:fov_card];

    [fov_card addSubview:make_hud_label(NSMakeRect(12, 9, 86, 18), @"Camera FOV",
                                        12.0, NSFontWeightMedium, [NSColor whiteColor])];
    fov_slider_ = [NSSlider sliderWithValue:cod3::kDefaultFovDeg
                                   minValue:cod3::kMinFovDeg
                                   maxValue:cod3::kMaxFovDeg
                                     target:self
                                     action:@selector(onFovChanged:)];
    fov_slider_.frame = NSMakeRect(102, 8, 286, 20);
    fov_slider_.continuous = YES;
    [fov_card addSubview:fov_slider_];

    fov_val_lbl_ = make_hud_label(NSMakeRect(396, 9, 148, 18),
                                  format_fov_readout(cod3::kDefaultFovDeg, 16.0 / 9.0),
                                  12.0, NSFontWeightMedium, [NSColor whiteColor]);
    fov_val_lbl_.font = [NSFont monospacedDigitSystemFontOfSize:12.0 weight:NSFontWeightMedium];
    [fov_card addSubview:fov_val_lbl_];

    NSButton* fov_reset_btn = make_hud_button(NSMakeRect(bar_w - 86, 6, 76, 24), @"Reset 65°",
                                              self, @selector(onResetFovClicked:), 0);
    [fov_card addSubview:fov_reset_btn];

    const NSRect body_rect = NSMakeRect(22, 58, kW - 44, kH - 210); // 636 x 394
    [self buildSaveStatesTab:body_rect parent:bg];
    [self buildKeyboardMouseTab:body_rect parent:bg];
    [self buildControllerTab:body_rect parent:bg];
    [self selectTabIndex:0];

    // Footer divider
    NSBox* sep = [[NSBox alloc] initWithFrame:NSMakeRect(22, 48, kW - 44, 1)];
    sep.boxType = NSBoxSeparator;
    [bg addSubview:sep];

    // Footer status, Close Game & Resume buttons
    status_lbl_ = make_hud_label(NSMakeRect(22, 16, kW - 312, 20),
                                 @"Paused — press F1 or Resume to continue",
                                 11.5, NSFontWeightRegular, [NSColor secondaryLabelColor]);
    [bg addSubview:status_lbl_];

    NSButton* close_btn = make_hud_button(NSMakeRect(kW - 282, 12, 108, 28),
                                          @"Close Game",
                                          self, @selector(onCloseGameClicked:), 0);
    close_btn.controlSize = NSControlSizeRegular;
    close_btn.font = [NSFont systemFontOfSize:12.5 weight:NSFontWeightSemibold];
    close_btn.contentTintColor = [NSColor systemRedColor];
    close_btn.keyEquivalent = @"";
    [bg addSubview:close_btn];

    NSButton* resume_btn = make_hud_button(NSMakeRect(kW - 166, 12, 144, 28),
                                           @"Resume Game (F1)",
                                           self, @selector(onResumeClicked:), 0);
    resume_btn.controlSize = NSControlSizeRegular;
    resume_btn.font = [NSFont systemFontOfSize:12.5 weight:NSFontWeightSemibold];
    resume_btn.contentTintColor = [NSColor controlAccentColor];
    resume_btn.keyEquivalent = @"";
    [bg addSubview:resume_btn];
}

- (void)buildSaveStatesTab:(NSRect)frame parent:(NSView*)parent {
    NSView* container = [[NSView alloc] initWithFrame:frame];
    tab_views_[0] = container;
    [parent addSubview:container];

    const CGFloat w = frame.size.width;
    const CGFloat h = frame.size.height;

    NSTextField* hdr = make_hud_label(
        NSMakeRect(0, h - 20, w, 16),
        @"10 Compressed Slots (click Slot # to choose the active F5 Quick-Save / F9 Quick-Load slot)",
        11.0, NSFontWeightRegular, [NSColor secondaryLabelColor]);
    [container addSubview:hdr];

    const CGFloat row_h = 36.0;
    for (int i = 0; i < cod3::kNumSaveSlots; ++i) {
        const int slot = i + 1;
        const CGFloat y = h - 26.0 - static_cast<CGFloat>(i + 1) * row_h;

        NSView* row = [[NSView alloc] initWithFrame:NSMakeRect(0, y, w, row_h - 4.0)];
        row.wantsLayer = YES;
        row.layer.cornerRadius = 6.0;
        row.layer.backgroundColor = [[NSColor colorWithWhite:1.0 alpha:(i % 2 == 0 ? 0.055 : 0.030)] CGColor];
        [container addSubview:row];

        NSButton* sel_btn = make_hud_button(NSMakeRect(8, 4, 62, 24),
                                            [NSString stringWithFormat:@"Slot %02d", slot],
                                            self, @selector(onSelectSaveSlot:), slot);
        slot_sel_btns_[i] = sel_btn;
        [row addSubview:sel_btn];

        NSTextField* info_lbl = make_hud_label(NSMakeRect(78, 7, w - 282, 18),
                                               @"Empty Slot",
                                               11.5, NSFontWeightRegular, [NSColor tertiaryLabelColor]);
        info_lbl.font = [NSFont monospacedDigitSystemFontOfSize:11.5 weight:NSFontWeightRegular];
        slot_info_lbls_[i] = info_lbl;
        [row addSubview:info_lbl];

        NSButton* save_btn = make_hud_button(NSMakeRect(w - 196, 4, 60, 24), @"Save",
                                             self, @selector(onSaveSlotClicked:), slot);
        [row addSubview:save_btn];

        NSButton* load_btn = make_hud_button(NSMakeRect(w - 130, 4, 60, 24), @"Load",
                                             self, @selector(onLoadSlotClicked:), slot);
        slot_load_btns_[i] = load_btn;
        [row addSubview:load_btn];

        NSButton* clr_btn = make_hud_button(NSMakeRect(w - 64, 4, 56, 24), @"Clear",
                                            self, @selector(onClearSlotClicked:), slot);
        slot_clear_btns_[i] = clr_btn;
        [row addSubview:clr_btn];
    }
}

- (void)buildKeyboardMouseTab:(NSRect)frame parent:(NSView*)parent {
    NSView* container = [[NSView alloc] initWithFrame:frame];
    tab_views_[1] = container;
    [parent addSubview:container];

    const CGFloat w = frame.size.width;
    const CGFloat h = frame.size.height;

    // Mouse settings card
    NSView* card = [[NSView alloc] initWithFrame:NSMakeRect(0, h - 86, w, 84)];
    card.wantsLayer = YES;
    card.layer.cornerRadius = 8.0;
    card.layer.backgroundColor = [[NSColor colorWithWhite:1.0 alpha:0.05] CGColor];
    [container addSubview:card];

    [card addSubview:make_hud_label(NSMakeRect(12, 52, 130, 18), @"Mouse Sensitivity",
                                    12.0, NSFontWeightMedium, [NSColor whiteColor])];
    sens_slider_ = [NSSlider sliderWithValue:1.0 minValue:0.2 maxValue:4.0
                                      target:self action:@selector(onMouseSensChanged:)];
    sens_slider_.frame = NSMakeRect(142, 50, 290, 20);
    sens_slider_.continuous = YES;
    [card addSubview:sens_slider_];

    sens_val_lbl_ = make_hud_label(NSMakeRect(440, 52, 56, 18), @"1.00x",
                                   12.0, NSFontWeightMedium, [NSColor whiteColor]);
    sens_val_lbl_.font = [NSFont monospacedDigitSystemFontOfSize:12.0 weight:NSFontWeightMedium];
    [card addSubview:sens_val_lbl_];

    NSButton* reset_kb = make_hud_button(NSMakeRect(w - 128, 48, 116, 24), @"Reset Defaults",
                                         self, @selector(onResetKeyboardClicked:), 0);
    [card addSubview:reset_kb];

    kb_invert_chk_ = [NSButton checkboxWithTitle:@"Invert Mouse Y-Axis"
                                          target:self action:@selector(onKeyboardCheckboxChanged:)];
    kb_invert_chk_.frame = NSMakeRect(12, 16, 185, 20);
    [card addSubview:kb_invert_chk_];

    direct_mouse_chk_ = [NSButton checkboxWithTitle:@"Direct Raw Mouse Aim (click or F2 to lock)"
                                             target:self action:@selector(onKeyboardCheckboxChanged:)];
    direct_mouse_chk_.frame = NSMakeRect(215, 16, 360, 20);
    [card addSubview:direct_mouse_chk_];

    NSTextField* hint = make_hud_label(
        NSMakeRect(0, h - 108, w, 16),
        @"Mouse: LMB Fire · RMB Aim · MMB Frag · Scroll Switch Weapon  —  Click any key below to rebind (Esc cancels)",
        10.8, NSFontWeightRegular, [NSColor secondaryLabelColor]);
    [container addSubview:hint];

    // Scrollable keyboard bindings list
    NSScrollView* scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, w, h - 116)];
    scroll.hasVerticalScroller = YES;
    scroll.drawsBackground = NO;
    scroll.borderType = NSNoBorder;

    int kb_count = 0;
    for (size_t i = 0; i < cod3::kGameActionCount; ++i) {
        if (cod3::action_is_keyboard_rebindable(static_cast<cod3::GameAction>(i))) ++kb_count;
    }
    const CGFloat row_h = 30.0;
    Cod3FlippedView* doc = [[Cod3FlippedView alloc] initWithFrame:NSMakeRect(0, 0, w - 16, kb_count * row_h + 4)];
    int row_idx = 0;
    for (size_t i = 0; i < cod3::kGameActionCount; ++i) {
        const auto act = static_cast<cod3::GameAction>(i);
        if (!cod3::action_is_keyboard_rebindable(act)) continue;
        const CGFloat y = static_cast<CGFloat>(row_idx) * row_h + 2.0;
        NSView* row = [[NSView alloc] initWithFrame:NSMakeRect(0, y, w - 18, row_h - 3.0)];
        row.wantsLayer = YES;
        row.layer.cornerRadius = 5.0;
        row.layer.backgroundColor = [[NSColor colorWithWhite:1.0 alpha:(row_idx % 2 == 0 ? 0.05 : 0.025)] CGColor];
        [doc addSubview:row];

        [row addSubview:make_hud_label(NSMakeRect(10, 5, w - 200, 17),
                                       [NSString stringWithUTF8String:cod3::action_display_name(act)],
                                       12.0, NSFontWeightRegular, [NSColor whiteColor])];
        NSButton* b = make_hud_button(NSMakeRect(w - 182, 2, 154, 23), @"Unbound",
                                      self, @selector(onRebindKeyboardClicked:), static_cast<NSInteger>(i));
        kb_bind_btns_[i] = b;
        [row addSubview:b];
        ++row_idx;
    }
    scroll.documentView = doc;
    [container addSubview:scroll];
}

- (void)buildControllerTab:(NSRect)frame parent:(NSView*)parent {
    NSView* container = [[NSView alloc] initWithFrame:frame];
    tab_views_[2] = container;
    [parent addSubview:container];

    const CGFloat w = frame.size.width;
    const CGFloat h = frame.size.height;

    // Top controller banner + preset + sensitivity + tuning card
    NSView* card = [[NSView alloc] initWithFrame:NSMakeRect(0, h - 154, w, 152)];
    card.wantsLayer = YES;
    card.layer.cornerRadius = 8.0;
    card.layer.backgroundColor = [[NSColor colorWithWhite:1.0 alpha:0.05] CGColor];
    [container addSubview:card];

    pad_banner_lbl_ = make_hud_label(NSMakeRect(12, 124, w - 24, 18),
                                     @"Controller: Checking...",
                                     12.0, NSFontWeightSemibold, [NSColor systemGreenColor]);
    [card addSubview:pad_banner_lbl_];

    [card addSubview:make_hud_label(NSMakeRect(12, 92, 100, 18), @"Control Preset",
                                    12.0, NSFontWeightMedium, [NSColor whiteColor])];
    preset_seg_ = [NSSegmentedControl segmentedControlWithLabels:@[@"Modern FPS (LT/RT)", @"Classic PS2 (LB/RB)"]
                                                    trackingMode:NSSegmentSwitchTrackingSelectOne
                                                          target:self
                                                          action:@selector(onPresetChanged:)];
    preset_seg_.frame = NSMakeRect(116, 88, 356, 24);
    preset_seg_.controlSize = NSControlSizeSmall;
    preset_seg_.selectedSegment = 0;
    [card addSubview:preset_seg_];

    NSButton* reset_pad = make_hud_button(NSMakeRect(w - 128, 88, 116, 24), @"Reset Defaults",
                                          self, @selector(onResetControllerClicked:), 0);
    [card addSubview:reset_pad];

    [card addSubview:make_hud_label(NSMakeRect(12, 56, 102, 18), @"Look Sensitivity",
                                    12.0, NSFontWeightMedium, [NSColor whiteColor])];
    pad_sens_slider_ = [NSSlider sliderWithValue:1.0 minValue:0.25 maxValue:3.0
                                          target:self action:@selector(onControllerSensChanged:)];
    pad_sens_slider_.frame = NSMakeRect(116, 54, 290, 20);
    pad_sens_slider_.continuous = YES;
    [card addSubview:pad_sens_slider_];

    pad_sens_val_lbl_ = make_hud_label(NSMakeRect(414, 56, 56, 18), @"1.00x",
                                       12.0, NSFontWeightMedium, [NSColor whiteColor]);
    pad_sens_val_lbl_.font = [NSFont monospacedDigitSystemFontOfSize:12.0 weight:NSFontWeightMedium];
    [card addSubview:pad_sens_val_lbl_];

    [card addSubview:make_hud_label(NSMakeRect(12, 22, 98, 18), @"Stick Deadzone",
                                    12.0, NSFontWeightMedium, [NSColor whiteColor])];
    dz_slider_ = [NSSlider sliderWithValue:0.12 minValue:0.0 maxValue:0.45
                                    target:self action:@selector(onDeadzoneChanged:)];
    dz_slider_.frame = NSMakeRect(116, 20, 150, 20);
    dz_slider_.continuous = YES;
    [card addSubview:dz_slider_];

    dz_val_lbl_ = make_hud_label(NSMakeRect(272, 22, 44, 18), @"12%",
                                 12.0, NSFontWeightMedium, [NSColor whiteColor]);
    dz_val_lbl_.font = [NSFont monospacedDigitSystemFontOfSize:12.0 weight:NSFontWeightMedium];
    [card addSubview:dz_val_lbl_];

    pad_invert_chk_ = [NSButton checkboxWithTitle:@"Invert Look Y"
                                           target:self action:@selector(onControllerCheckboxChanged:)];
    pad_invert_chk_.frame = NSMakeRect(326, 22, 124, 20);
    [card addSubview:pad_invert_chk_];

    rumble_chk_ = [NSButton checkboxWithTitle:@"Rumble (Haptics)"
                                       target:self action:@selector(onControllerCheckboxChanged:)];
    rumble_chk_.frame = NSMakeRect(462, 22, 160, 20);
    [card addSubview:rumble_chk_];

    NSTextField* hint = make_hud_label(
        NSMakeRect(0, h - 176, w, 16),
        @"Click any action below and press a controller button to remap (Esc cancels)",
        10.8, NSFontWeightRegular, [NSColor secondaryLabelColor]);
    [container addSubview:hint];

    // Scrollable controller bindings list
    NSScrollView* scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, w, h - 184)];
    scroll.hasVerticalScroller = YES;
    scroll.drawsBackground = NO;
    scroll.borderType = NSNoBorder;

    int pad_count = 0;
    for (size_t i = 0; i < cod3::kGameActionCount; ++i) {
        if (cod3::action_is_gamepad_rebindable(static_cast<cod3::GameAction>(i))) ++pad_count;
    }
    const CGFloat row_h = 30.0;
    Cod3FlippedView* doc = [[Cod3FlippedView alloc] initWithFrame:NSMakeRect(0, 0, w - 16, pad_count * row_h + 4)];
    int row_idx = 0;
    for (size_t i = 0; i < cod3::kGameActionCount; ++i) {
        const auto act = static_cast<cod3::GameAction>(i);
        if (!cod3::action_is_gamepad_rebindable(act)) continue;
        const CGFloat y = static_cast<CGFloat>(row_idx) * row_h + 2.0;
        NSView* row = [[NSView alloc] initWithFrame:NSMakeRect(0, y, w - 18, row_h - 3.0)];
        row.wantsLayer = YES;
        row.layer.cornerRadius = 5.0;
        row.layer.backgroundColor = [[NSColor colorWithWhite:1.0 alpha:(row_idx % 2 == 0 ? 0.05 : 0.025)] CGColor];
        [doc addSubview:row];

        [row addSubview:make_hud_label(NSMakeRect(10, 5, w - 200, 17),
                                       [NSString stringWithUTF8String:cod3::action_display_name(act)],
                                       12.0, NSFontWeightRegular, [NSColor whiteColor])];
        NSButton* b = make_hud_button(NSMakeRect(w - 182, 2, 154, 23), @"Unbound",
                                      self, @selector(onRebindGamepadClicked:), static_cast<NSInteger>(i));
        pad_bind_btns_[i] = b;
        [row addSubview:b];
        ++row_idx;
    }
    scroll.documentView = doc;
    [container addSubview:scroll];
}

- (void)selectTabIndex:(NSInteger)idx {
    for (int i = 0; i < 3; ++i) {
        if (tab_views_[i]) tab_views_[i].hidden = (i != idx);
    }
}

- (void)centerOverGameWindow {
    if (!panel_ || !state_) return;
    NSRect target = NSMakeRect(200, 200, 1280, 720);
    if (state_->window) {
        target = state_->window.frame;
    } else if (NSScreen* scr = cod3::PlatformState::primary_screen()) {
        target = scr.visibleFrame;
    }
    const NSRect pf = panel_.frame;
    const CGFloat x = std::floor(target.origin.x + (target.size.width  - pf.size.width)  * 0.5);
    const CGFloat y = std::floor(target.origin.y + (target.size.height - pf.size.height) * 0.5);
    [panel_ setFrameOrigin:NSMakePoint(x, y)];
}

- (void)openOverlay {
    if (!state_ || !panel_) return;
    state_->was_captured_before_overlay = state_->mouse_captured.load(std::memory_order_acquire);
    state_->overlay_open.store(true, std::memory_order_release);
    state_->set_mouse_capture(false);
    [NSEvent setMouseCoalescingEnabled:YES];
    state_->stop_all_haptics(false);
    {
        std::lock_guard<std::mutex> lk(state_->input_mtx);
        state_->clear_held_input_locked();
        state_->rebind_kb_action  = -1;
        state_->rebind_pad_action = -1;
    }
    [self refreshAll];
    [self centerOverGameWindow];
    if (state_->window && panel_.parentWindow != state_->window) {
        [state_->window addChildWindow:panel_ ordered:NSWindowAbove];
    }
    [panel_ makeKeyAndOrderFront:nil];
}

- (void)closeOverlay {
    if (!state_ || !panel_) return;
    {
        std::lock_guard<std::mutex> lk(state_->input_mtx);
        state_->rebind_kb_action  = -1;
        state_->rebind_pad_action = -1;
        state_->clear_held_input_locked();
    }
    if (state_->window && panel_.parentWindow == state_->window) {
        [state_->window removeChildWindow:panel_];
    }
    [panel_ orderOut:nil];
    state_->overlay_open.store(false, std::memory_order_release);
    if (state_->window) {
        [state_->window makeKeyAndOrderFront:nil];
        if (state_->view) {
            [state_->window makeFirstResponder:state_->view];
        }
    }
    state_->apply_presentation_options();
    const bool restore_cap = state_->was_captured_before_overlay;
    state_->was_captured_before_overlay = false;
    if (restore_cap &&
        state_->cfg.direct_mouse &&
        state_->focused.load(std::memory_order_acquire) &&
        !state_->should_quit.load(std::memory_order_acquire)) {
        state_->set_mouse_capture(true);
    }
}

- (void)refreshAll {
    if (!state_ || !panel_) return;

    cod3::ControlsConfig cfg{};
    std::array<cod3::SaveSlotInfo, cod3::kNumSaveSlots> slots{};
    std::string status;
    int kb_arm = -1;
    int pad_arm = -1;
    {
        std::lock_guard<std::mutex> lk(state_->input_mtx);
        cfg     = state_->controls_cfg;
        slots   = state_->save_slots;
        status  = state_->overlay_status;
        kb_arm  = state_->rebind_kb_action;
        pad_arm = state_->rebind_pad_action;
    }

    // Persistent Camera FOV bar
    const double fov_aspect = (state_->cfg.height > 0u)
                                  ? (static_cast<double>(state_->cfg.width) / static_cast<double>(state_->cfg.height))
                                  : (16.0 / 9.0);
    if (fov_slider_)  fov_slider_.doubleValue = std::clamp(cfg.fov_deg, cod3::kMinFovDeg, cod3::kMaxFovDeg);
    if (fov_val_lbl_) fov_val_lbl_.stringValue = format_fov_readout(cfg.fov_deg, fov_aspect);

    // Tab 0: Save Slots
    for (int i = 0; i < cod3::kNumSaveSlots; ++i) {
        const int slot = i + 1;
        const auto& s = slots[static_cast<size_t>(i)];
        const bool is_sel = (cfg.selected_save_slot == slot);
        if (slot_sel_btns_[i]) {
            slot_sel_btns_[i].title = [NSString stringWithFormat:is_sel ? @"● %02d" : @"Slot %02d", slot];
            slot_sel_btns_[i].contentTintColor = is_sel ? [NSColor controlAccentColor] : nil;
        }
        if (slot_info_lbls_[i]) {
            slot_info_lbls_[i].stringValue = format_slot_summary(s);
            slot_info_lbls_[i].textColor = s.occupied ? [NSColor whiteColor] : [NSColor tertiaryLabelColor];
        }
        if (slot_load_btns_[i])  slot_load_btns_[i].enabled  = s.occupied ? YES : NO;
        if (slot_clear_btns_[i]) slot_clear_btns_[i].enabled = s.occupied ? YES : NO;
    }

    // Tab 1: Keyboard & Mouse
    if (sens_slider_)      sens_slider_.doubleValue = cfg.mouse_sensitivity;
    if (sens_val_lbl_)     sens_val_lbl_.stringValue = [NSString stringWithFormat:@"%.2fx", cfg.mouse_sensitivity];
    if (kb_invert_chk_)    kb_invert_chk_.state = cfg.mouse_invert_y ? NSControlStateValueOn : NSControlStateValueOff;
    if (direct_mouse_chk_) direct_mouse_chk_.state = cfg.direct_mouse ? NSControlStateValueOn : NSControlStateValueOff;
    for (size_t i = 0; i < cod3::kGameActionCount; ++i) {
        if (!kb_bind_btns_[i]) continue;
        if (kb_arm == static_cast<int>(i)) {
            kb_bind_btns_[i].title = @"Press any key...";
            kb_bind_btns_[i].contentTintColor = [NSColor systemYellowColor];
        } else {
            kb_bind_btns_[i].title = [NSString stringWithUTF8String:cod3::keycode_display_name(cfg.key_bindings[i])];
            kb_bind_btns_[i].contentTintColor = nil;
        }
    }

    // Tab 2: Controller
    if (pad_banner_lbl_) {
        GCController* c = state_->select_controller_for_port(0);
        if (c) {
            NSString* vname = c.vendorName ? c.vendorName : @"Game Controller";
            pad_banner_lbl_.stringValue = [NSString stringWithFormat:@"● Connected: %@", vname];
            pad_banner_lbl_.textColor = [NSColor systemGreenColor];
        } else {
            pad_banner_lbl_.stringValue = @"○ No controller connected (pair DualSense, Xbox, or USB gamepad)";
            pad_banner_lbl_.textColor = [NSColor systemOrangeColor];
        }
    }
    if (preset_seg_) {
        preset_seg_.selectedSegment = (cfg.controller_preset == cod3::ControllerPreset::ModernFPS) ? 0 : 1;
    }
    if (pad_sens_slider_)  pad_sens_slider_.doubleValue = cfg.controller_sensitivity;
    if (pad_sens_val_lbl_) pad_sens_val_lbl_.stringValue = [NSString stringWithFormat:@"%.2fx", cfg.controller_sensitivity];
    if (dz_slider_)        dz_slider_.doubleValue = cfg.deadzone;
    if (dz_val_lbl_)     dz_val_lbl_.stringValue = [NSString stringWithFormat:@"%.0f%%", cfg.deadzone * 100.0f];
    if (pad_invert_chk_) pad_invert_chk_.state = cfg.pad_invert_y ? NSControlStateValueOn : NSControlStateValueOff;
    if (rumble_chk_)     rumble_chk_.state = cfg.rumble ? NSControlStateValueOn : NSControlStateValueOff;
    for (size_t i = 0; i < cod3::kGameActionCount; ++i) {
        if (!pad_bind_btns_[i]) continue;
        if (pad_arm == static_cast<int>(i)) {
            pad_bind_btns_[i].title = @"Press button...";
            pad_bind_btns_[i].contentTintColor = [NSColor systemYellowColor];
        } else {
            pad_bind_btns_[i].title = [NSString stringWithUTF8String:cod3::gamepad_button_display_name(cfg.pad_bindings[i])];
            pad_bind_btns_[i].contentTintColor = nil;
        }
    }

    if (status_lbl_) {
        status_lbl_.stringValue = [NSString stringWithUTF8String:status.c_str()];
    }
}

- (void)teardown {
    if (panel_) {
        if (state_ && state_->window && panel_.parentWindow == state_->window) {
            [state_->window removeChildWindow:panel_];
        }
        panel_.delegate = nil;
        [panel_ close];
        panel_ = nil;
    }
    state_ = nil;
}

// NSWindowDelegate
- (BOOL)windowShouldClose:(NSWindow*)sender {
    (void)sender;
    [self closeOverlay];
    return NO;
}

// Actions
- (void)onTabChanged:(NSSegmentedControl*)sender {
    if (state_) {
        std::lock_guard<std::mutex> lk(state_->input_mtx);
        state_->rebind_kb_action  = -1;
        state_->rebind_pad_action = -1;
    }
    [self selectTabIndex:sender.selectedSegment];
    [self refreshAll];
}

- (void)onCloseGameClicked:(id)sender {
    (void)sender;
    if (!state_) return;
    state_->was_captured_before_overlay = false;
    state_->should_quit.store(true, std::memory_order_release);
    [self closeOverlay];
}

- (void)onResumeClicked:(id)sender {
    (void)sender;
    [self closeOverlay];
}

- (void)onFovChanged:(NSSlider*)sender {
    if (!state_) return;
    const float deg = std::clamp(std::roundf(static_cast<float>(sender.doubleValue)),
                                 cod3::kMinFovDeg, cod3::kMaxFovDeg);
    {
        std::lock_guard<std::mutex> lk(state_->input_mtx);
        state_->controls_cfg.fov_deg = deg;
        state_->push_overlay_cmd_locked(cod3::OverlayCmdKind::ControlsChanged);
    }
    const double fov_aspect = (state_->cfg.height > 0u)
                                  ? (static_cast<double>(state_->cfg.width) / static_cast<double>(state_->cfg.height))
                                  : (16.0 / 9.0);
    if (fov_val_lbl_) {
        fov_val_lbl_.stringValue = format_fov_readout(deg, fov_aspect);
    }
}

- (void)onResetFovClicked:(id)sender {
    (void)sender;
    if (!state_) return;
    {
        std::lock_guard<std::mutex> lk(state_->input_mtx);
        state_->controls_cfg.fov_deg = cod3::kDefaultFovDeg;
        state_->overlay_status = "Camera FOV reset to default (65 deg)";
        state_->push_overlay_cmd_locked(cod3::OverlayCmdKind::ControlsChanged);
    }
    [self refreshAll];
}

- (void)onSelectSaveSlot:(NSButton*)sender {
    if (!state_) return;
    const int slot = std::clamp<int>(static_cast<int>(sender.tag), 1, cod3::kNumSaveSlots);
    {
        std::lock_guard<std::mutex> lk(state_->input_mtx);
        state_->controls_cfg.selected_save_slot = slot;
        state_->overlay_status = "Quick-Save/Load (F5/F9) slot set to Slot " +
                                 ((slot < 10) ? ("0" + std::to_string(slot)) : std::to_string(slot));
        state_->push_overlay_cmd_locked(cod3::OverlayCmdKind::ControlsChanged, slot);
    }
    [self refreshAll];
}

- (void)onSaveSlotClicked:(NSButton*)sender {
    if (!state_) return;
    const int slot = std::clamp<int>(static_cast<int>(sender.tag), 1, cod3::kNumSaveSlots);
    {
        std::lock_guard<std::mutex> lk(state_->input_mtx);
        state_->controls_cfg.selected_save_slot = slot;
        state_->overlay_status = "Saving Slot " + ((slot < 10) ? ("0" + std::to_string(slot)) : std::to_string(slot)) + "...";
        state_->push_overlay_cmd_locked(cod3::OverlayCmdKind::SaveSlot, slot);
        state_->push_overlay_cmd_locked(cod3::OverlayCmdKind::ControlsChanged, slot);
    }
    [self refreshAll];
}

- (void)onLoadSlotClicked:(NSButton*)sender {
    if (!state_) return;
    const int slot = std::clamp<int>(static_cast<int>(sender.tag), 1, cod3::kNumSaveSlots);
    {
        std::lock_guard<std::mutex> lk(state_->input_mtx);
        state_->controls_cfg.selected_save_slot = slot;
        state_->overlay_status = "Loading Slot " + ((slot < 10) ? ("0" + std::to_string(slot)) : std::to_string(slot)) + "...";
        state_->push_overlay_cmd_locked(cod3::OverlayCmdKind::LoadSlot, slot);
    }
    [self refreshAll];
}

- (void)onClearSlotClicked:(NSButton*)sender {
    if (!state_) return;
    const int slot = std::clamp<int>(static_cast<int>(sender.tag), 1, cod3::kNumSaveSlots);
    {
        std::lock_guard<std::mutex> lk(state_->input_mtx);
        state_->push_overlay_cmd_locked(cod3::OverlayCmdKind::ClearSlot, slot);
    }
}

- (void)onMouseSensChanged:(NSSlider*)sender {
    if (!state_) return;
    {
        std::lock_guard<std::mutex> lk(state_->input_mtx);
        state_->controls_cfg.mouse_sensitivity = std::clamp(static_cast<float>(sender.doubleValue), 0.2f, 4.0f);
        state_->sync_cfg_from_controls_locked();
        state_->push_overlay_cmd_locked(cod3::OverlayCmdKind::ControlsChanged);
    }
    if (sens_val_lbl_) {
        sens_val_lbl_.stringValue = [NSString stringWithFormat:@"%.2fx", sender.doubleValue];
    }
}

- (void)onKeyboardCheckboxChanged:(id)sender {
    (void)sender;
    if (!state_) return;
    {
        std::lock_guard<std::mutex> lk(state_->input_mtx);
        state_->controls_cfg.mouse_invert_y = (kb_invert_chk_.state == NSControlStateValueOn);
        state_->controls_cfg.direct_mouse   = (direct_mouse_chk_.state == NSControlStateValueOn);
        state_->sync_cfg_from_controls_locked();
        state_->overlay_status = "Saved Keyboard & Mouse settings";
        state_->push_overlay_cmd_locked(cod3::OverlayCmdKind::ControlsChanged);
    }
    [self refreshAll];
}

- (void)onRebindKeyboardClicked:(NSButton*)sender {
    if (!state_) return;
    const int idx = static_cast<int>(sender.tag);
    if (idx < 0 || idx >= static_cast<int>(cod3::kGameActionCount)) return;
    {
        std::lock_guard<std::mutex> lk(state_->input_mtx);
        state_->rebind_kb_action  = idx;
        state_->rebind_pad_action = -1;
        state_->overlay_status = std::string("Press any key for ") +
                                 cod3::action_display_name(static_cast<cod3::GameAction>(idx)) +
                                 " (Esc cancels)";
    }
    [self refreshAll];
}

- (void)onResetKeyboardClicked:(id)sender {
    (void)sender;
    if (!state_) return;
    {
        std::lock_guard<std::mutex> lk(state_->input_mtx);
        state_->rebind_kb_action = -1;
        state_->controls_cfg.reset_keyboard_defaults();
        state_->controls_cfg.mouse_sensitivity = 1.0f;
        state_->controls_cfg.mouse_invert_y    = false;
        state_->controls_cfg.direct_mouse      = true;
        state_->sync_cfg_from_controls_locked();
        state_->overlay_status = "Keyboard & Mouse restored to defaults";
        state_->push_overlay_cmd_locked(cod3::OverlayCmdKind::ControlsChanged);
    }
    [self refreshAll];
}

- (void)onPresetChanged:(NSSegmentedControl*)sender {
    if (!state_) return;
    const auto preset = (sender.selectedSegment == 0)
                            ? cod3::ControllerPreset::ModernFPS
                            : cod3::ControllerPreset::ClassicPS2;
    {
        std::lock_guard<std::mutex> lk(state_->input_mtx);
        state_->rebind_pad_action = -1;
        state_->controls_cfg.apply_controller_preset(preset);
        state_->overlay_status = (preset == cod3::ControllerPreset::ModernFPS)
                                     ? "Controller preset: Modern FPS (LT Aim / RT Fire / LB Smoke / RB Frag)"
                                     : "Controller preset: Classic PS2 (LB Aim / RB Fire / LT Smoke / RT Frag)";
        state_->push_overlay_cmd_locked(cod3::OverlayCmdKind::ControlsChanged);
    }
    [self refreshAll];
}

- (void)onControllerSensChanged:(NSSlider*)sender {
    if (!state_) return;
    {
        std::lock_guard<std::mutex> lk(state_->input_mtx);
        state_->controls_cfg.controller_sensitivity = std::clamp(static_cast<float>(sender.doubleValue), 0.25f, 3.0f);
        state_->push_overlay_cmd_locked(cod3::OverlayCmdKind::ControlsChanged);
    }
    if (pad_sens_val_lbl_) {
        pad_sens_val_lbl_.stringValue = [NSString stringWithFormat:@"%.2fx", sender.doubleValue];
    }
}

- (void)onDeadzoneChanged:(NSSlider*)sender {
    if (!state_) return;
    {
        std::lock_guard<std::mutex> lk(state_->input_mtx);
        state_->controls_cfg.deadzone = std::clamp(static_cast<float>(sender.doubleValue), 0.0f, 0.45f);
        state_->sync_cfg_from_controls_locked();
        state_->push_overlay_cmd_locked(cod3::OverlayCmdKind::ControlsChanged);
    }
    if (dz_val_lbl_) {
        dz_val_lbl_.stringValue = [NSString stringWithFormat:@"%.0f%%", sender.doubleValue * 100.0];
    }
}

- (void)onControllerCheckboxChanged:(id)sender {
    (void)sender;
    if (!state_) return;
    {
        std::lock_guard<std::mutex> lk(state_->input_mtx);
        state_->controls_cfg.pad_invert_y = (pad_invert_chk_.state == NSControlStateValueOn);
        state_->controls_cfg.rumble       = (rumble_chk_.state == NSControlStateValueOn);
        state_->sync_cfg_from_controls_locked();
        state_->overlay_status = "Saved Controller settings";
        state_->push_overlay_cmd_locked(cod3::OverlayCmdKind::ControlsChanged);
    }
    if (!state_->cfg.enable_rumble) {
        state_->stop_all_haptics(false);
    }
    [self refreshAll];
}

- (void)onRebindGamepadClicked:(NSButton*)sender {
    if (!state_) return;
    const int idx = static_cast<int>(sender.tag);
    if (idx < 0 || idx >= static_cast<int>(cod3::kGameActionCount)) return;
    uint32_t cur_mask = 0u;
    GCController* gc = state_->select_controller_for_port(0);
    if (gc && gc.extendedGamepad) {
        std::lock_guard<std::mutex> glk(state_->gc_mtx);
        if (state_->active_gc_p1 == gc && state_->gc_live_p1.valid) {
            cur_mask = state_->gc_live_p1.rebind_mask;
        } else {
            uint8_t lt = 0, rt = 0;
            cur_mask = cod3::read_gc_extended_pad(gc.extendedGamepad, lt, rt, 0.45f);
        }
    }
    {
        std::lock_guard<std::mutex> lk(state_->input_mtx);
        state_->rebind_kb_action     = -1;
        state_->rebind_pad_action    = idx;
        state_->rebind_pad_prev_mask = cur_mask;
        state_->overlay_status = std::string("Press any controller button for ") +
                                 cod3::action_display_name(static_cast<cod3::GameAction>(idx)) +
                                 " (Esc cancels)";
    }
    [self refreshAll];
}

- (void)onResetControllerClicked:(id)sender {
    (void)sender;
    if (!state_) return;
    {
        std::lock_guard<std::mutex> lk(state_->input_mtx);
        state_->rebind_pad_action = -1;
        state_->controls_cfg.apply_controller_preset(cod3::ControllerPreset::ModernFPS);
        state_->controls_cfg.controller_sensitivity = 1.0f;
        state_->controls_cfg.deadzone               = 0.12f;
        state_->controls_cfg.pad_invert_y           = false;
        state_->controls_cfg.rumble                 = true;
        state_->sync_cfg_from_controls_locked();
        state_->overlay_status = "Controller restored to defaults (Modern FPS: LT Aim / RT Fire)";
        state_->push_overlay_cmd_locked(cod3::OverlayCmdKind::ControlsChanged);
    }
    [self refreshAll];
}

@end

// ============================================================================
// Main Window Delegate
// ============================================================================

@interface Cod3WindowDelegate : NSObject <NSWindowDelegate, NSApplicationDelegate> {
@public
    cod3::PlatformState* impl_;
}
@end

@implementation Cod3WindowDelegate
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication*)sender {
    (void)sender;
    if (impl_) impl_->should_quit.store(true, std::memory_order_release);
    return NSTerminateCancel;
}
- (BOOL)windowShouldClose:(NSWindow*)sender {
    (void)sender;
    if (impl_) impl_->should_quit.store(true, std::memory_order_release);
    return YES;
}
- (void)windowDidBecomeKey:(NSNotification*)notification {
    (void)notification;
    if (impl_) {
        impl_->focused.store(true, std::memory_order_release);
        impl_->apply_presentation_options();
    }
}
- (void)windowDidResignKey:(NSNotification*)notification {
    (void)notification;
    if (!impl_) return;
    // Stay focused when transferring key status to our own F1 overlay panel
    if (impl_->overlay_open.load(std::memory_order_acquire) && [NSApp isActive]) {
        return;
    }
    impl_->focused.store(false, std::memory_order_release);
    impl_->was_captured_before_overlay = false;
    impl_->apply_presentation_options();
    impl_->set_mouse_capture(false);
    [NSEvent setMouseCoalescingEnabled:YES];
    impl_->stop_all_haptics(false);
    impl_->clear_held_input();
}
- (void)syncBackingMetrics {
    if (impl_) impl_->sync_backing_metrics();
}
- (void)windowDidResize:(NSNotification*)notification {
    (void)notification;
    [self syncBackingMetrics];
    if (impl_ && impl_->overlay_ctrl && impl_->overlay_open.load(std::memory_order_acquire)) {
        [impl_->overlay_ctrl centerOverGameWindow];
    }
}
- (void)windowDidChangeBackingProperties:(NSNotification*)notification {
    (void)notification;
    [self syncBackingMetrics];
}
- (void)windowDidEnterFullScreen:(NSNotification*)notification {
    (void)notification;
    if (impl_) impl_->fullscreen.store(true, std::memory_order_release);
}
- (void)windowDidExitFullScreen:(NSNotification*)notification {
    (void)notification;
    if (impl_) impl_->fullscreen.store(false, std::memory_order_release);
}
@end

namespace cod3 {

static mach_timebase_info_data_t get_timebase() noexcept {
    static mach_timebase_info_data_t tb = [] {
        mach_timebase_info_data_t t{};
        mach_timebase_info(&t);
        if (t.denom == 0) {
            t.numer = 1;
            t.denom = 1;
        }
        return t;
    }();
    return tb;
}

Platform::Platform() : impl_(std::make_unique<Impl>()) {}

Platform::~Platform() {
    shutdown();
}

bool Platform::init(const PlatformConfig& cfg) {
    shutdown();
    impl_->cfg = cfg;
    impl_->should_quit.store(false, std::memory_order_relaxed);
    impl_->focused.store(true, std::memory_order_relaxed);
    impl_->fullscreen.store(cfg.fullscreen, std::memory_order_relaxed);
    impl_->overlay_open.store(false, std::memory_order_relaxed);
    impl_->drawable_w.store(std::max<uint32_t>(1u, cfg.width), std::memory_order_relaxed);
    impl_->drawable_h.store(std::max<uint32_t>(1u, cfg.height), std::memory_order_relaxed);
    impl_->last_pace_ns = now_ns();
    {
        std::lock_guard<std::mutex> lk(impl_->input_mtx);
        impl_->controls_cfg.mouse_sensitivity = std::clamp(cfg.mouse_sensitivity, 0.2f, 4.0f);
        impl_->controls_cfg.deadzone          = std::clamp(cfg.deadzone, 0.0f, 0.45f);
        impl_->controls_cfg.mouse_invert_y    = cfg.invert_y;
        impl_->controls_cfg.pad_invert_y      = cfg.invert_y;
        impl_->controls_cfg.direct_mouse      = cfg.direct_mouse;
        impl_->controls_cfg.rumble            = cfg.enable_rumble;
    }

    if (cfg.headless) {
        // Strictly offscreen: never touch NSApplication / NSWindow / WindowServer
        impl_->initialized = true;
        return true;
    }

    @autoreleasepool {
        NSApplication* app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        [app finishLaunching];

        NSScreen* screen = Impl::primary_screen();
        const CGFloat backing_scale = (screen && screen.backingScaleFactor > 0.0) ? screen.backingScaleFactor : 1.0;
        CGFloat pt_w = std::max<CGFloat>(320.0, static_cast<CGFloat>(cfg.width) / backing_scale);
        CGFloat pt_h = std::max<CGFloat>(240.0, static_cast<CGFloat>(cfg.height) / backing_scale);
        NSRect win_rect = NSMakeRect(100, 100, pt_w, pt_h);
        if (screen) {
            const NSRect vf = screen.visibleFrame;
            if (vf.size.width > 0.0 && vf.size.height > 0.0 &&
                (pt_w > vf.size.width || pt_h > vf.size.height)) {
                const CGFloat fit = std::min(vf.size.width / pt_w, vf.size.height / pt_h);
                pt_w = std::max<CGFloat>(320.0, std::floor(pt_w * fit));
                pt_h = std::max<CGFloat>(240.0, std::floor(pt_h * fit));
            }
            win_rect = NSMakeRect(
                std::floor(vf.origin.x + (vf.size.width - pt_w) * 0.5),
                std::floor(vf.origin.y + (vf.size.height - pt_h) * 0.5),
                pt_w, pt_h);
        }
        impl_->saved_win_frame = win_rect;

        const NSUInteger windowed_style =
            NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
            NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable;
        const bool start_fs = cfg.fullscreen && (screen != nil);
        const NSUInteger style = start_fs ? NSWindowStyleMaskBorderless : windowed_style;
        const NSRect init_rect = start_fs ? screen.frame : win_rect;
        NSWindow* win = [[Cod3Window alloc] initWithContentRect:init_rect
                                                      styleMask:style
                                                        backing:NSBackingStoreBuffered
                                                          defer:NO];
        if (!win) {
            log_msg(LogLevel::Error, "platform", "Failed to create NSWindow");
            return false;
        }
        [win setReleasedWhenClosed:NO];

        [win setTitle:[NSString stringWithUTF8String:cfg.title.c_str()]];
        [win setBackgroundColor:[NSColor blackColor]];
        [win setOpaque:YES];
        [win setCollectionBehavior:NSWindowCollectionBehaviorFullScreenPrimary];
        [win setAcceptsMouseMovedEvents:YES];

        Cod3MetalView* view = [[Cod3MetalView alloc] initWithFrame:NSMakeRect(0, 0, init_rect.size.width, init_rect.size.height)];
        [win setContentView:view];
        [win makeFirstResponder:view];

        Cod3WindowDelegate* del = [[Cod3WindowDelegate alloc] init];
        del->impl_ = impl_.get();
        [win setDelegate:del];
        [app setDelegate:del];

        impl_->window   = win;
        impl_->view     = view;
        impl_->delegate = del;
        impl_->fullscreen.store(start_fs, std::memory_order_release);

        if (view.metalLayer) {
            view.metalLayer.displaySyncEnabled = cfg.vsync ? YES : NO;
        }
        impl_->sync_backing_metrics();

        dispatch_queue_attr_t gc_attr = dispatch_queue_attr_make_with_qos_class(
            DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0);
        impl_->gc_queue = dispatch_queue_create("com.siliconium.cod3.gc", gc_attr);
        impl_->gc_alive = std::make_shared<std::atomic<bool>>(true);
        impl_->last_gcmouse_ns.store(0ULL, std::memory_order_relaxed);
        impl_->overlay_needs_refresh.store(false, std::memory_order_relaxed);
        impl_->was_captured_before_overlay = false;

        // Enable background GameController delivery because SiliconiumCOD3 runs as an unbundled helper
        // (Info.plist unbound at launch); gameplay & rebind reads remain strictly gated on focused && !overlay_open.
        [GCController setShouldMonitorBackgroundEvents:YES];

        cod3::PlatformState* raw_impl = impl_.get();
        std::shared_ptr<std::atomic<bool>> alive = impl_->gc_alive;
        NSNotificationCenter* nc = [NSNotificationCenter defaultCenter];
        impl_->gc_connect_obs =
            [nc addObserverForName:GCControllerDidConnectNotification
                            object:nil
                             queue:nil
                        usingBlock:^(NSNotification* note) {
                            if (!alive || !alive->load(std::memory_order_acquire)) return;
                            GCController* c = note.object;
                            raw_impl->attach_controller(c);
                            log_msg(LogLevel::Info, "input", "Controller connected: %s",
                                    c.vendorName ? [c.vendorName UTF8String] : "GameController");
                            raw_impl->overlay_needs_refresh.store(true, std::memory_order_release);
                        }];
        impl_->gc_disconnect_obs =
            [nc addObserverForName:GCControllerDidDisconnectNotification
                            object:nil
                             queue:nil
                        usingBlock:^(NSNotification* note) {
                            if (!alive || !alive->load(std::memory_order_acquire)) return;
                            GCController* c = note.object;
                            raw_impl->detach_controller(c);
                            log_msg(LogLevel::Info, "input", "Controller disconnected: %s",
                                    c.vendorName ? [c.vendorName UTF8String] : "GameController");
                            raw_impl->stop_all_haptics(true);
                            raw_impl->overlay_needs_refresh.store(true, std::memory_order_release);
                        }];
        impl_->gcmouse_connect_obs =
            [nc addObserverForName:GCMouseDidConnectNotification
                            object:nil
                             queue:nil
                        usingBlock:^(NSNotification* note) {
                            if (!alive || !alive->load(std::memory_order_acquire)) return;
                            GCMouse* m = note.object;
                            raw_impl->attach_mouse(m);
                            log_msg(LogLevel::Info, "input", "Raw GCMouse connected: %s",
                                    m.vendorName ? [m.vendorName UTF8String] : "Mouse");
                        }];
        impl_->gcmouse_disconnect_obs =
            [nc addObserverForName:GCMouseDidDisconnectNotification
                            object:nil
                             queue:nil
                        usingBlock:^(NSNotification* note) {
                            if (!alive || !alive->load(std::memory_order_acquire)) return;
                            GCMouse* m = note.object;
                            raw_impl->detach_mouse(m);
                            if ([GCMouse mice].count == 0) {
                                raw_impl->last_gcmouse_ns.store(0ULL, std::memory_order_release);
                            }
                            log_msg(LogLevel::Info, "input", "Raw GCMouse disconnected: %s",
                                    m.vendorName ? [m.vendorName UTF8String] : "Mouse");
                        }];
        impl_->gcmouse_current_obs =
            [nc addObserverForName:GCMouseDidBecomeCurrentNotification
                            object:nil
                             queue:nil
                        usingBlock:^(NSNotification* note) {
                            if (!alive || !alive->load(std::memory_order_acquire)) return;
                            GCMouse* m = note.object;
                            raw_impl->attach_mouse(m ? m : [GCMouse current]);
                        }];
        impl_->app_resign_obs =
            [nc addObserverForName:NSApplicationDidResignActiveNotification
                            object:nil
                             queue:nil
                        usingBlock:^(NSNotification*) {
                            if (!alive || !alive->load(std::memory_order_acquire)) return;
                            raw_impl->focused.store(false, std::memory_order_release);
                            raw_impl->was_captured_before_overlay = false;
                            raw_impl->apply_presentation_options();
                            raw_impl->set_mouse_capture(false);
                            [NSEvent setMouseCoalescingEnabled:YES];
                            raw_impl->stop_all_haptics(false);
                            raw_impl->clear_held_input();
                        }];
        impl_->app_become_obs =
            [nc addObserverForName:NSApplicationDidBecomeActiveNotification
                            object:nil
                             queue:nil
                        usingBlock:^(NSNotification*) {
                            if (!alive || !alive->load(std::memory_order_acquire)) return;
                            raw_impl->focused.store(true, std::memory_order_release);
                            raw_impl->apply_presentation_options();
                        }];

        // Attach already-connected controllers & physical mice immediately and start wireless discovery.
        for (GCController* c in [GCController controllers]) {
            impl_->attach_controller(c);
        }
        impl_->select_controller_for_port(0);
        impl_->ensure_gc_mice_attached();
        [GCController startWirelessControllerDiscoveryWithCompletionHandler:nil];
        impl_->gc_discovery_active = true;

        if (start_fs) {
            [win setFrame:screen.frame display:YES];
            impl_->apply_presentation_options();
        }
        [win makeKeyAndOrderFront:nil];
        if (@available(macOS 14.0, *)) {
            [app activate];
        } else {
            [app activateIgnoringOtherApps:YES];
        }
        impl_->sync_backing_metrics();
    }

    impl_->initialized = true;
    return true;
}

void Platform::shutdown() {
    if (!impl_) return;
    stop_audio();

    if (!impl_->cfg.headless) {
        @autoreleasepool {
            if (impl_->gc_alive) {
                impl_->gc_alive->store(false, std::memory_order_seq_cst);
            }
            NSNotificationCenter* nc = [NSNotificationCenter defaultCenter];
            if (impl_->gc_connect_obs) {
                [nc removeObserver:impl_->gc_connect_obs];
                impl_->gc_connect_obs = nil;
            }
            if (impl_->gc_disconnect_obs) {
                [nc removeObserver:impl_->gc_disconnect_obs];
                impl_->gc_disconnect_obs = nil;
            }
            if (impl_->gcmouse_connect_obs) {
                [nc removeObserver:impl_->gcmouse_connect_obs];
                impl_->gcmouse_connect_obs = nil;
            }
            if (impl_->gcmouse_disconnect_obs) {
                [nc removeObserver:impl_->gcmouse_disconnect_obs];
                impl_->gcmouse_disconnect_obs = nil;
            }
            if (impl_->gcmouse_current_obs) {
                [nc removeObserver:impl_->gcmouse_current_obs];
                impl_->gcmouse_current_obs = nil;
            }
            if (impl_->app_resign_obs) {
                [nc removeObserver:impl_->app_resign_obs];
                impl_->app_resign_obs = nil;
            }
            if (impl_->app_become_obs) {
                [nc removeObserver:impl_->app_become_obs];
                impl_->app_become_obs = nil;
            }
            if (impl_->gc_discovery_active) {
                [GCController stopWirelessControllerDiscovery];
                impl_->gc_discovery_active = false;
            }
            for (GCController* c in [GCController controllers]) {
                impl_->detach_controller(c);
            }
            for (GCMouse* m in [GCMouse mice]) {
                impl_->detach_mouse(m);
            }
            {
                std::lock_guard<std::mutex> lk(impl_->gc_mtx);
                impl_->active_gc_p1 = nil;
                impl_->gc_live_p1   = PlatformState::GcPadSnapshot{};
            }
            if (impl_->gc_queue) {
                dispatch_sync(impl_->gc_queue, ^{});
                impl_->gc_queue = nil;
            }
            impl_->gc_alive.reset();
            impl_->last_gcmouse_ns.store(0ULL, std::memory_order_relaxed);
            impl_->was_captured_before_overlay = false;
            if (impl_->overlay_ctrl) {
                [impl_->overlay_ctrl teardown];
                impl_->overlay_ctrl = nil;
            }
            impl_->overlay_open.store(false, std::memory_order_release);
            impl_->stop_all_haptics(true);
            impl_->set_mouse_capture(false);
            [NSEvent setMouseCoalescingEnabled:YES];
            impl_->fullscreen.store(false, std::memory_order_release);
            impl_->apply_presentation_options();
            if (impl_->window) {
                [impl_->window setDelegate:nil];
                [impl_->window close];
                impl_->window = nil;
            }
            if ([NSApp delegate] == impl_->delegate) {
                [NSApp setDelegate:nil];
            }
            impl_->view = nil;
            impl_->delegate = nil;
        }
    }
    impl_->initialized = false;
}

void* Platform::metal_layer() const {
    if (!impl_ || impl_->cfg.headless || !impl_->view) {
        return nullptr;
    }
    return (__bridge void*)impl_->view.metalLayer;
}

void Platform::poll_events() {
    poll_events_wait(0.0);
}

void Platform::poll_events_wait(double timeout_sec) {
    if (!impl_ || !impl_->initialized || impl_->cfg.headless) {
        return;
    }

    @autoreleasepool {
        // Pump CoreFoundation default mode so GameController / GCMouse / XPC notifications never starve.
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.0, false);

        auto bind_keyboard_code = [&](uint16_t kc) {
            int act_idx = -1;
            {
                std::lock_guard<std::mutex> lk(impl_->input_mtx);
                act_idx = impl_->rebind_kb_action;
                if (act_idx < 0 || act_idx >= static_cast<int>(kGameActionCount)) return;
                if (is_reserved_hotkey(kc)) {
                    impl_->overlay_status = std::string(keycode_display_name(kc)) +
                                            " is a reserved engine hotkey — choose another key";
                } else {
                    const uint16_t prev_kc = impl_->controls_cfg.key_bindings[static_cast<size_t>(act_idx)];
                    for (size_t j = 0; j < kGameActionCount; ++j) {
                        if (j != static_cast<size_t>(act_idx) &&
                            action_is_keyboard_rebindable(static_cast<GameAction>(j)) &&
                            impl_->controls_cfg.key_bindings[j] == kc) {
                            impl_->controls_cfg.key_bindings[j] = prev_kc;
                        }
                    }
                    impl_->controls_cfg.key_bindings[static_cast<size_t>(act_idx)] = kc;
                    impl_->rebind_kb_action = -1;
                    impl_->overlay_status = std::string("Bound ") +
                                            action_display_name(static_cast<GameAction>(act_idx)) +
                                            " -> " + keycode_display_name(kc);
                    impl_->push_overlay_cmd_locked(OverlayCmdKind::ControlsChanged);
                }
            }
            if (impl_->overlay_ctrl) [impl_->overlay_ctrl refreshAll];
        };

        NSDate* first_until = (timeout_sec > 0.0)
                                  ? [NSDate dateWithTimeIntervalSinceNow:timeout_sec]
                                  : [NSDate distantPast];
        for (bool first = true; ; first = false) {
            NSEvent* ev = [NSApp nextEventMatchingMask:NSEventMaskAny
                                             untilDate:(first ? first_until : [NSDate distantPast])
                                                inMode:NSDefaultRunLoopMode
                                               dequeue:YES];
            if (ev == nil) break;
            const NSEventType type = [ev type];
            const bool hud_open = impl_->overlay_open.load(std::memory_order_acquire);

            if (type == NSEventTypeKeyDown || type == NSEventTypeKeyUp) {
                const uint16_t kc = [ev keyCode];
                const bool down = (type == NSEventTypeKeyDown);
                const NSEventModifierFlags mods = [ev modifierFlags];
                const bool has_cmd = (mods & NSEventModifierFlagCommand) != 0;

                // Cmd+Q always triggers clean shutdown (flushes mc0 & Metal cache)
                if (down && has_cmd && kc == 12) {
                    impl_->should_quit.store(true, std::memory_order_release);
                    continue;
                }

                // Keyboard/gamepad rebind capture inside the F1 overlay
                if (hud_open) {
                    int kb_arm = -1;
                    int pad_arm = -1;
                    {
                        std::lock_guard<std::mutex> lk(impl_->input_mtx);
                        kb_arm  = impl_->rebind_kb_action;
                        pad_arm = impl_->rebind_pad_action;
                    }
                    if (kb_arm >= 0) {
                        if (down && ![ev isARepeat]) {
                            if (kc == 53u) {
                                {
                                    std::lock_guard<std::mutex> lk(impl_->input_mtx);
                                    impl_->rebind_kb_action = -1;
                                    impl_->overlay_status   = "Key rebind cancelled";
                                }
                                if (impl_->overlay_ctrl) [impl_->overlay_ctrl refreshAll];
                            } else if (kc < 256u) {
                                bind_keyboard_code(kc);
                            }
                        }
                        continue;
                    }
                    if (pad_arm >= 0 && down && kc == 53u && ![ev isARepeat]) {
                        {
                            std::lock_guard<std::mutex> lk(impl_->input_mtx);
                            impl_->rebind_pad_action = -1;
                            impl_->overlay_status    = "Controller rebind cancelled";
                        }
                        if (impl_->overlay_ctrl) [impl_->overlay_ctrl refreshAll];
                        continue;
                    }
                }

                // Engine-level hotkeys (non-repeat)
                if (down && ![ev isARepeat]) {
                    if (kc == 122u) { // F1: Toggle Pause & Settings Overlay
                        set_overlay_open(!hud_open);
                        continue;
                    }
                    if (kc == 103u) { // F11: Toggle Borderless Fullscreen
                        toggle_fullscreen();
                        continue;
                    }
                    if (kc == 96u) { // F5: Quick Save active slot
                        {
                            std::lock_guard<std::mutex> lk(impl_->input_mtx);
                            impl_->push_overlay_cmd_locked(OverlayCmdKind::SaveSlot,
                                                           impl_->controls_cfg.selected_save_slot);
                        }
                        continue;
                    }
                    if (kc == 101u) { // F9: Quick Load active slot
                        {
                            std::lock_guard<std::mutex> lk(impl_->input_mtx);
                            impl_->push_overlay_cmd_locked(OverlayCmdKind::LoadSlot,
                                                           impl_->controls_cfg.selected_save_slot);
                        }
                        continue;
                    }
                    if (!hud_open && kc == 120u && impl_->cfg.direct_mouse) { // F2: Toggle Mouse Lock
                        const bool next_cap = !impl_->mouse_captured.load(std::memory_order_acquire);
                        impl_->set_mouse_capture(next_cap);
                        continue;
                    }
                    if (hud_open && kc == 53u) { // Esc closes Pause & Settings Overlay
                        set_overlay_open(false);
                        continue;
                    }
                    if (!hud_open && kc == 53u && impl_->mouse_captured.load(std::memory_order_acquire)) {
                        impl_->set_mouse_capture(false);
                        continue;
                    }
                }

                if (hud_open) {
                    if (has_cmd) {
                        [NSApp sendEvent:ev];
                    }
                    continue;
                }

                if (kc < 256u) {
                    std::lock_guard<std::mutex> lk(impl_->input_mtx);
                    impl_->keys[kc] = down;
                }
                if (has_cmd) {
                    [NSApp sendEvent:ev];
                }
                continue;
            }

            if (type == NSEventTypeFlagsChanged) {
                const NSEventModifierFlags mods = [ev modifierFlags];
                const uint16_t kc = [ev keyCode];
                if (hud_open) {
                    int kb_arm = -1;
                    {
                        std::lock_guard<std::mutex> lk(impl_->input_mtx);
                        kb_arm = impl_->rebind_kb_action;
                    }
                    if (kb_arm >= 0) {
                        const bool shift_down = (mods & NSEventModifierFlagShift) != 0;
                        const bool ctrl_down  = (mods & NSEventModifierFlagControl) != 0;
                        const bool opt_down   = (mods & NSEventModifierFlagOption) != 0;
                        if ((kc == 56u || kc == 60u) && shift_down) {
                            bind_keyboard_code(kc);
                            continue;
                        }
                        if (kc == 59u && ctrl_down) {
                            bind_keyboard_code(59u);
                            continue;
                        }
                        if (kc == 58u && opt_down) {
                            bind_keyboard_code(58u);
                            continue;
                        }
                    }
                } else {
                    std::lock_guard<std::mutex> lk(impl_->input_mtx);
                    impl_->keys[56] = (mods & NSEventModifierFlagShift) != 0;
                    impl_->keys[60] = (mods & NSEventModifierFlagShift) != 0;
                    impl_->keys[59] = (mods & NSEventModifierFlagControl) != 0;
                    impl_->keys[58] = (mods & NSEventModifierFlagOption) != 0;
                }
                [NSApp sendEvent:ev];
                continue;
            }

            // While the F1 overlay is open, route all mouse/scroll events strictly to Cocoa controls
            if (hud_open) {
                [NSApp sendEvent:ev];
                continue;
            }

            const bool was_captured = impl_->mouse_captured.load(std::memory_order_acquire);
            if (type == NSEventTypeMouseMoved ||
                type == NSEventTypeLeftMouseDragged ||
                type == NSEventTypeRightMouseDragged ||
                type == NSEventTypeOtherMouseDragged) {
                // Only use coalesced NSEvent deltas as fallback (e.g. built-in trackpad) when raw
                // unaccelerated GCMouse has not delivered motion recently (zero double-counting).
                const uint64_t gcm_ns = impl_->last_gcmouse_ns.load(std::memory_order_acquire);
                const uint64_t t_now  = now_ns();
                const bool gcmouse_recent = (gcm_ns != 0ULL) && (t_now >= gcm_ns) &&
                                            ((t_now - gcm_ns) <= 1'500'000'000ULL);
                if (!gcmouse_recent) {
                    std::lock_guard<std::mutex> lk(impl_->input_mtx);
                    impl_->mouse_dx_accum += static_cast<double>([ev deltaX]);
                    impl_->mouse_dy_accum += static_cast<double>([ev deltaY]);
                }
                if (was_captured) continue;
            } else if (type == NSEventTypeLeftMouseDown || type == NSEventTypeLeftMouseUp) {
                bool click_in_view = true;
                if (type == NSEventTypeLeftMouseDown &&
                    !impl_->fullscreen.load(std::memory_order_acquire) &&
                    impl_->window && impl_->view) {
                    if ([ev window] != impl_->window) {
                        click_in_view = false;
                    } else {
                        const NSPoint pt = [impl_->view convertPoint:[ev locationInWindow] fromView:nil];
                        click_in_view = NSPointInRect(pt, impl_->view.bounds) ? true : false;
                    }
                }
                if (type == NSEventTypeLeftMouseDown && click_in_view && impl_->cfg.direct_mouse &&
                    impl_->focused.load(std::memory_order_acquire) &&
                    !was_captured) {
                    impl_->set_mouse_capture(true);
                    std::lock_guard<std::mutex> lk(impl_->input_mtx);
                    impl_->swallow_capture_lmb = true;
                    impl_->mouse_buttons[0]    = false;
                    continue;
                } else {
                    std::lock_guard<std::mutex> lk(impl_->input_mtx);
                    if (type == NSEventTypeLeftMouseUp) {
                        impl_->swallow_capture_lmb = false;
                        impl_->mouse_buttons[0]    = false;
                    } else if (!impl_->swallow_capture_lmb) {
                        impl_->mouse_buttons[0] = true;
                    }
                    if (was_captured) continue;
                }
            } else if (type == NSEventTypeRightMouseDown || type == NSEventTypeRightMouseUp) {
                {
                    std::lock_guard<std::mutex> lk(impl_->input_mtx);
                    impl_->mouse_buttons[1] = (type == NSEventTypeRightMouseDown);
                }
                if (was_captured) continue;
            } else if (type == NSEventTypeOtherMouseDown || type == NSEventTypeOtherMouseUp) {
                const NSInteger btn = [ev buttonNumber];
                if (btn >= 2 && btn < 5) {
                    std::lock_guard<std::mutex> lk(impl_->input_mtx);
                    impl_->mouse_buttons[btn] = (type == NSEventTypeOtherMouseDown);
                }
                if (was_captured) continue;
            } else if (type == NSEventTypeScrollWheel) {
                if (std::fabs([ev scrollingDeltaY]) > 0.05) {
                    std::lock_guard<std::mutex> lk(impl_->input_mtx);
                    impl_->scroll_weapon_frames = 3;
                }
                if (was_captured) continue;
            }
            [NSApp sendEvent:ev];
        }

        // Poll GameController button edges while controller rebinding is armed in the F1 overlay
        if (impl_->overlay_open.load(std::memory_order_acquire) &&
            impl_->focused.load(std::memory_order_acquire)) {
            int pad_arm = -1;
            uint32_t prev_mask = 0u;
            {
                std::lock_guard<std::mutex> lk(impl_->input_mtx);
                pad_arm   = impl_->rebind_pad_action;
                prev_mask = impl_->rebind_pad_prev_mask;
            }
            if (pad_arm >= 0) {
                GCController* gc = impl_->select_controller_for_port(0);
                if (gc && gc.extendedGamepad) {
                    uint32_t cur_mask = 0u;
                    {
                        std::lock_guard<std::mutex> glk(impl_->gc_mtx);
                        if (impl_->active_gc_p1 == gc && impl_->gc_live_p1.valid) {
                            cur_mask = impl_->gc_live_p1.rebind_mask;
                        } else {
                            uint8_t lt = 0, rt = 0;
                            cur_mask = read_gc_extended_pad(gc.extendedGamepad, lt, rt, 0.45f);
                        }
                    }
                    const uint32_t newly_pressed = cur_mask & ~prev_mask;
                    if (newly_pressed != 0u) {
                        GamepadButtonId picked = GamepadButtonId::None;
                        for (uint32_t b = 1u; b < static_cast<uint32_t>(GamepadButtonId::Count); ++b) {
                            if (newly_pressed & (1u << b)) {
                                picked = static_cast<GamepadButtonId>(b);
                                break;
                            }
                        }
                        if (picked != GamepadButtonId::None) {
                            {
                                std::lock_guard<std::mutex> lk(impl_->input_mtx);
                                const auto prev_btn = impl_->controls_cfg.pad_bindings[static_cast<size_t>(pad_arm)];
                                for (size_t j = 0; j < kGameActionCount; ++j) {
                                    if (j != static_cast<size_t>(pad_arm) &&
                                        action_is_gamepad_rebindable(static_cast<GameAction>(j)) &&
                                        impl_->controls_cfg.pad_bindings[j] == picked) {
                                        impl_->controls_cfg.pad_bindings[j] = prev_btn;
                                    }
                                }
                                impl_->controls_cfg.pad_bindings[static_cast<size_t>(pad_arm)] = picked;
                                impl_->rebind_pad_action    = -1;
                                impl_->rebind_pad_prev_mask = cur_mask;
                                impl_->overlay_status = std::string("Bound ") +
                                                        action_display_name(static_cast<GameAction>(pad_arm)) +
                                                        " -> " + gamepad_button_display_name(picked);
                                impl_->push_overlay_cmd_locked(OverlayCmdKind::ControlsChanged);
                            }
                            if (impl_->overlay_ctrl) [impl_->overlay_ctrl refreshAll];
                        }
                    } else {
                        std::lock_guard<std::mutex> lk(impl_->input_mtx);
                        impl_->rebind_pad_prev_mask = cur_mask;
                    }
                }
            }
        }

        if (impl_->overlay_needs_refresh.exchange(false, std::memory_order_acq_rel) &&
            impl_->overlay_ctrl &&
            impl_->overlay_open.load(std::memory_order_acquire)) {
            [impl_->overlay_ctrl refreshAll];
        }

        [NSApp updateWindows];
    }
}

bool Platform::should_quit() const {
    return impl_ ? impl_->should_quit.load(std::memory_order_acquire) : true;
}

bool Platform::is_focused() const {
    return impl_ ? impl_->focused.load(std::memory_order_acquire) : false;
}

bool Platform::is_fullscreen() const {
    return impl_ ? impl_->fullscreen.load(std::memory_order_acquire) : false;
}

void Platform::toggle_fullscreen() {
    if (!impl_ || impl_->cfg.headless || !impl_->window) return;
    @autoreleasepool {
        NSWindow* win = impl_->window;
        const bool next_fs = !impl_->fullscreen.load(std::memory_order_acquire);
        if (next_fs) {
            impl_->saved_win_frame = win.frame;
            NSScreen* scr = win.screen ? win.screen : Impl::primary_screen();
            if (!scr) return;
            [win setStyleMask:NSWindowStyleMaskBorderless];
            [win setFrame:scr.frame display:YES];
            impl_->fullscreen.store(true, std::memory_order_release);
            impl_->apply_presentation_options();
        } else {
            impl_->fullscreen.store(false, std::memory_order_release);
            impl_->apply_presentation_options();
            const NSUInteger windowed_style =
                NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable;
            [win setStyleMask:windowed_style];
            [win setTitle:[NSString stringWithUTF8String:impl_->cfg.title.c_str()]];
            [win setFrame:impl_->saved_win_frame display:YES];
        }
        [win makeKeyAndOrderFront:nil];
        if (impl_->view) {
            [win makeFirstResponder:impl_->view];
        }
        impl_->sync_backing_metrics();
        if (impl_->overlay_ctrl && impl_->overlay_open.load(std::memory_order_acquire)) {
            [impl_->overlay_ctrl centerOverGameWindow];
            [impl_->overlay_ctrl->panel_ makeKeyAndOrderFront:nil];
        }
    }
}

void Platform::get_drawable_size(uint32_t& w, uint32_t& h) const {
    if (!impl_) {
        w = 0;
        h = 0;
        return;
    }
    w = impl_->drawable_w.load(std::memory_order_acquire);
    h = impl_->drawable_h.load(std::memory_order_acquire);
}

int Platform::display_max_hz() const {
    if (!impl_ || impl_->cfg.headless) {
        return (impl_ && impl_->cfg.target_hz > 0) ? impl_->cfg.target_hz : 60;
    }
    @autoreleasepool {
        NSScreen* scr = (impl_->window && impl_->window.screen) ? impl_->window.screen : Impl::primary_screen();
        if (scr) {
            const NSInteger fps = [scr maximumFramesPerSecond];
            if (fps >= 30) {
                return static_cast<int>(std::clamp<NSInteger>(fps, 30, 240));
            }
        }
    }
    return 60;
}

PadState Platform::poll_pad(int port) {
    PadState st{};
    if (!impl_ || port < 0 || port > 1) {
        st.connected = false;
        return st;
    }

    ControlsConfig ctrl_snap{};
    const bool hud_open = impl_->overlay_open.load(std::memory_order_acquire);
    const bool live_active = !impl_->cfg.headless &&
                             impl_->focused.load(std::memory_order_acquire) &&
                             !hud_open;

    {
        std::lock_guard<std::mutex> lk(impl_->input_mtx);
        if (impl_->has_injected[port]) {
            return impl_->injected_pad[port];
        }
        ctrl_snap = impl_->controls_cfg;

        if (port == 0 && live_active) {
            const bool* k = impl_->keys;
            auto key_pressed = [&](GameAction a) -> bool {
                const uint16_t kc = ctrl_snap.key_bindings[static_cast<size_t>(a)];
                return kc < 256u && k[kc];
            };

            int lx = 128;
            int ly = 128;
            if (key_pressed(GameAction::MoveLeft))     lx -= 127;
            if (key_pressed(GameAction::MoveRight))    lx += 127;
            if (key_pressed(GameAction::MoveForward))  ly -= 127;
            if (key_pressed(GameAction::MoveBackward)) ly += 127;
            st.lx = static_cast<uint8_t>(std::clamp(lx, 0, 255));
            st.ly = static_cast<uint8_t>(std::clamp(ly, 0, 255));

            for (size_t i = 0; i < kGameActionCount; ++i) {
                const auto act = static_cast<GameAction>(i);
                const uint16_t mask = action_ds2_button_mask(act);
                if (mask != 0u && key_pressed(act)) {
                    st.buttons |= mask;
                }
            }

            // Ergonomic non-conflicting secondary bindings (only active if key isn't bound elsewhere)
            if (k[36] && !is_key_bound_anywhere(ctrl_snap, 36u)) st.buttons |= Ds2Btn::CROSS;    // Return
            if (k[76] && !is_key_bound_anywhere(ctrl_snap, 76u)) st.buttons |= Ds2Btn::CROSS;    // Numpad Enter
            if (k[14] && !is_key_bound_anywhere(ctrl_snap, 14u)) st.buttons |= Ds2Btn::SQUARE;   // E -> Use
            if (k[19] && !is_key_bound_anywhere(ctrl_snap, 19u)) st.buttons |= Ds2Btn::TRIANGLE; // 2 -> Switch
            if (k[59] && !is_key_bound_anywhere(ctrl_snap, 59u)) st.buttons |= Ds2Btn::CIRCLE;   // Ctrl -> Crouch

            // Mouse action buttons
            if (impl_->mouse_buttons[0]) st.buttons |= Ds2Btn::R1; // LMB -> Fire
            if (impl_->mouse_buttons[1]) st.buttons |= Ds2Btn::L1; // RMB -> ADS
            if (impl_->mouse_buttons[2]) st.buttons |= Ds2Btn::R2; // MMB -> Frag Grenade
            if (impl_->mouse_buttons[3]) st.buttons |= Ds2Btn::R3; // Side4 -> Melee
            if (impl_->mouse_buttons[4]) st.buttons |= Ds2Btn::L2; // Side5 -> Smoke / Flash Grenade
            if (impl_->scroll_weapon_frames > 0) {
                st.buttons |= Ds2Btn::TRIANGLE;
                impl_->scroll_weapon_frames--;
            }

            if (!impl_->direct_viewangle) {
                st.mouse_dx = static_cast<float>(impl_->mouse_dx_accum);
                st.mouse_dy = static_cast<float>(impl_->mouse_dy_accum);
                impl_->mouse_dx_accum = 0.0;
                impl_->mouse_dy_accum = 0.0;
                if (impl_->mouse_captured.load(std::memory_order_relaxed) &&
                    (std::fabs(st.mouse_dx) > 0.01f || std::fabs(st.mouse_dy) > 0.01f)) {
                    const float sens = std::clamp(ctrl_snap.mouse_sensitivity, 0.2f, 4.0f) * 3.2f;
                    const float dy = ctrl_snap.mouse_invert_y ? -st.mouse_dy : st.mouse_dy;
                    st.rx = static_cast<uint8_t>(std::clamp<int>(static_cast<int>(std::lround(128.0f + st.mouse_dx * sens)), 0, 255));
                    st.ry = static_cast<uint8_t>(std::clamp<int>(static_cast<int>(std::lround(128.0f + dy * sens)), 0, 255));
                }
            }
            std::memcpy(st.mouse_buttons, impl_->mouse_buttons, sizeof(st.mouse_buttons));
        }
    }

    // Merge macOS GameController (GCController) state using active remappable preset (default: Modern FPS LT/RT!)
    bool gc_connected = false;
    uint8_t analog_override[12] = {};
    if (live_active) {
        @autoreleasepool {
            GCController* gc = impl_->select_controller_for_port(port);
            if (gc && gc.extendedGamepad) {
                gc_connected = true;
                PlatformState::GcPadSnapshot snap{};
                if (port == 0) {
                    std::lock_guard<std::mutex> glk(impl_->gc_mtx);
                    if (impl_->active_gc_p1 == gc && impl_->gc_live_p1.valid) {
                        snap = impl_->gc_live_p1;
                    }
                }
                if (!snap.valid) {
                    snap = PlatformState::snapshot_extended_pad(gc.extendedGamepad);
                }
                if (snap.valid) {
                    auto apply_radial_stick = [](float raw_x, float raw_y, float dz, float curve_exp,
                                                 bool invert_y, float scale, uint8_t& out_x, uint8_t& out_y) {
                        const float mag = std::hypot(raw_x, raw_y);
                        if (mag <= dz || mag < 1e-6f) return;
                        const float norm   = std::clamp((mag - dz) / std::max(1e-4f, 1.0f - dz), 0.0f, 1.0f);
                        const float curved = std::pow(norm, curve_exp) * scale;
                        const float nx     = std::clamp((raw_x / mag) * curved, -1.0f, 1.0f);
                        const float ny     = std::clamp((raw_y / mag) * curved, -1.0f, 1.0f);
                        const float sy     = invert_y ? -ny : ny;
                        out_x = static_cast<uint8_t>(std::clamp<int>(static_cast<int>(std::lround(128.0f + nx * 127.0f)), 0, 255));
                        out_y = static_cast<uint8_t>(std::clamp<int>(static_cast<int>(std::lround(128.0f + sy * 127.0f)), 0, 255));
                    };
                    const float dz = std::clamp(ctrl_snap.deadzone, 0.0f, 0.45f);
                    const float rs_scale = std::clamp(ctrl_snap.controller_sensitivity, 0.25f, 1.0f);
                    apply_radial_stick(snap.lx, snap.ly, dz, 1.0f, true, 1.0f, st.lx, st.ly);
                    apply_radial_stick(snap.rx, snap.ry, dz, 1.35f, !ctrl_snap.pad_invert_y, rs_scale, st.rx, st.ry);

                    const uint32_t gc_mask = snap.btn_mask;
                    const uint8_t lt_p     = snap.lt_p;
                    const uint8_t rt_p     = snap.rt_p;

                    for (size_t i = 0; i < kGameActionCount; ++i) {
                        const auto act = static_cast<GameAction>(i);
                        const uint16_t ds2_mask = action_ds2_button_mask(act);
                        if (ds2_mask == 0u) continue;
                        const GamepadButtonId btn = ctrl_snap.pad_bindings[i];
                        if (btn == GamepadButtonId::None) continue;
                        if (gc_mask & (1u << static_cast<uint32_t>(btn))) {
                            st.buttons |= ds2_mask;
                        }
                        // Route analog trigger pressure to whichever DS2 action LT/RT is mapped to
                        // (Modern FPS default: LT -> L1 Aim pressure[8], RT -> R1 Fire pressure[9])
                        const int pidx = ds2_pressure_index(ds2_mask);
                        if (pidx >= 0) {
                            if (btn == GamepadButtonId::L2_LT && lt_p > analog_override[pidx]) {
                                analog_override[pidx] = lt_p;
                            } else if (btn == GamepadButtonId::R2_RT && rt_p > analog_override[pidx]) {
                                analog_override[pidx] = rt_p;
                            }
                        }
                    }
                }
            }
        }
    }

    // Populate DS2 analog pressure channels (R/L/U/D/Tri/Cir/X/Sq/L1/R1/L2/R2)
    static constexpr uint16_t kPressureMasks[12] = {
        Ds2Btn::RIGHT, Ds2Btn::LEFT,   Ds2Btn::UP,    Ds2Btn::DOWN,
        Ds2Btn::TRIANGLE, Ds2Btn::CIRCLE, Ds2Btn::CROSS, Ds2Btn::SQUARE,
        Ds2Btn::L1,    Ds2Btn::R1,     Ds2Btn::L2,    Ds2Btn::R2,
    };
    for (int i = 0; i < 12; ++i) {
        if (analog_override[i] > 0u) {
            st.pressure[i] = analog_override[i];
        } else if (st.buttons & kPressureMasks[i]) {
            st.pressure[i] = 255u;
        }
    }

    st.connected = (port == 0) || gc_connected;
    return st;
}

void Platform::consume_mouse_delta(float& dx, float& dy) {
    dx = 0.0f;
    dy = 0.0f;
    if (!impl_ || impl_->cfg.headless) return;
    std::lock_guard<std::mutex> lk(impl_->input_mtx);
    if (impl_->mouse_captured.load(std::memory_order_acquire) &&
        impl_->focused.load(std::memory_order_acquire) &&
        !impl_->overlay_open.load(std::memory_order_acquire)) {
        dx = static_cast<float>(impl_->mouse_dx_accum);
        dy = static_cast<float>(impl_->mouse_dy_accum);
    }
    impl_->mouse_dx_accum = 0.0;
    impl_->mouse_dy_accum = 0.0;
}

void Platform::poll_controller_look(float& rx_norm, float& ry_norm) const {
    rx_norm = 0.0f;
    ry_norm = 0.0f;
    if (!impl_ || impl_->cfg.headless) return;
    if (!impl_->focused.load(std::memory_order_acquire) ||
        impl_->overlay_open.load(std::memory_order_acquire)) {
        return;
    }
    float dz = 0.12f;
    bool pad_invert_y = false;
    {
        std::lock_guard<std::mutex> lk(impl_->input_mtx);
        if (impl_->has_injected[0]) return;
        dz = std::clamp(impl_->controls_cfg.deadzone, 0.0f, 0.45f);
        pad_invert_y = impl_->controls_cfg.pad_invert_y;
    }
    @autoreleasepool {
        GCController* gc = impl_->select_controller_for_port(0);
        if (!gc || !gc.extendedGamepad) return;
        float raw_x = 0.0f;
        float raw_y = 0.0f;
        {
            std::lock_guard<std::mutex> glk(impl_->gc_mtx);
            if (impl_->active_gc_p1 == gc && impl_->gc_live_p1.valid) {
                raw_x = impl_->gc_live_p1.rx;
                raw_y = impl_->gc_live_p1.ry;
            } else {
                raw_x = gc.extendedGamepad.rightThumbstick.xAxis.value;
                raw_y = gc.extendedGamepad.rightThumbstick.yAxis.value;
            }
        }
        const float mag = std::hypot(raw_x, raw_y);
        if (mag <= dz || mag < 1e-6f) return;
        const float norm   = std::clamp((mag - dz) / std::max(1e-4f, 1.0f - dz), 0.0f, 1.0f);
        const float curved = std::pow(norm, 1.35f);
        const float nx     = std::clamp((raw_x / mag) * curved, -1.0f, 1.0f);
        const float ny     = std::clamp((raw_y / mag) * curved, -1.0f, 1.0f);
        rx_norm = nx;
        ry_norm = (!pad_invert_y) ? -ny : ny;
    }
}

void Platform::set_direct_mouse_viewangle(bool enabled) {
    if (!impl_) return;
    std::lock_guard<std::mutex> lk(impl_->input_mtx);
    impl_->direct_viewangle = enabled;
}

bool Platform::is_mouse_captured() const {
    return impl_ && impl_->mouse_captured.load(std::memory_order_acquire);
}

void Platform::inject_pad_state(int port, const PadState& st) {
    if (!impl_ || port < 0 || port > 1) return;
    std::lock_guard<std::mutex> lk(impl_->input_mtx);
    impl_->has_injected[port] = true;
    impl_->injected_pad[port] = st;
}

void Platform::clear_injected_pad(int port) {
    if (!impl_ || port < 0 || port > 1) return;
    std::lock_guard<std::mutex> lk(impl_->input_mtx);
    impl_->has_injected[port] = false;
}

void Platform::set_rumble(int port, uint8_t small_motor, uint8_t large_motor) {
    if (!impl_ || impl_->cfg.headless || port < 0 || port > 1) return;
    if (!impl_->cfg.enable_rumble ||
        !impl_->focused.load(std::memory_order_acquire) ||
        impl_->overlay_open.load(std::memory_order_acquire)) {
        std::lock_guard<std::mutex> lk(impl_->haptics_mtx);
        Impl::stop_haptic_channel(impl_->haptics[port].large_ch, false);
        Impl::stop_haptic_channel(impl_->haptics[port].small_ch, false);
        return;
    }

    @autoreleasepool {
        GCController* gc = impl_->select_controller_for_port(port);
        if (!gc || !gc.haptics) return;

        std::lock_guard<std::mutex> lk(impl_->haptics_mtx);
        auto& ph = impl_->haptics[port];
        if (ph.controller != gc) {
            Impl::stop_haptic_channel(ph.large_ch, true);
            Impl::stop_haptic_channel(ph.small_ch, true);
            ph.controller      = gc;
            ph.shared_locality = false;
            NSSet<GCHapticsLocality>* locs = gc.haptics.supportedLocalities;
            const bool has_dual = locs &&
                                  [locs containsObject:GCHapticsLocalityLeftHandle] &&
                                  [locs containsObject:GCHapticsLocalityRightHandle];
            ph.shared_locality = !has_dual;
        }

        const uint64_t t_now = now_ns();
        if (ph.shared_locality) {
            const uint8_t combined = std::max(large_motor, small_motor);
            const float sharp = (small_motor > large_motor) ? 0.75f : 0.25f;
            Impl::update_haptic_channel(ph.large_ch, gc, GCHapticsLocalityDefault, sharp, combined, t_now);
        } else {
            Impl::update_haptic_channel(ph.large_ch, gc, GCHapticsLocalityLeftHandle, 0.20f, large_motor, t_now);
            Impl::update_haptic_channel(ph.small_ch, gc, GCHapticsLocalityRightHandle, 0.85f, small_motor, t_now);
        }
    }
}

void Platform::set_controls_config(const ControlsConfig& cfg) {
    if (!impl_) return;
    {
        std::lock_guard<std::mutex> lk(impl_->input_mtx);
        impl_->controls_cfg = cfg;
        impl_->controls_cfg.mouse_sensitivity       = std::clamp(cfg.mouse_sensitivity, 0.2f, 4.0f);
        impl_->controls_cfg.deadzone                = std::clamp(cfg.deadzone, 0.0f, 0.45f);
        impl_->controls_cfg.controller_sensitivity  = std::clamp(cfg.controller_sensitivity, 0.25f, 3.0f);
        impl_->controls_cfg.selected_save_slot      = std::clamp(cfg.selected_save_slot, 1, kNumSaveSlots);
        impl_->sync_cfg_from_controls_locked();
    }
    if (!impl_->cfg.headless && impl_->overlay_ctrl) {
        @autoreleasepool {
            [impl_->overlay_ctrl refreshAll];
        }
    }
}

ControlsConfig Platform::controls_config() const {
    if (!impl_) return ControlsConfig::make_defaults();
    std::lock_guard<std::mutex> lk(impl_->input_mtx);
    return impl_->controls_cfg;
}

void Platform::set_controls_file_path(const std::string& path) {
    if (!impl_) return;
    std::lock_guard<std::mutex> lk(impl_->input_mtx);
    impl_->controls_file_path = path;
}

void Platform::set_save_slots(const std::array<SaveSlotInfo, kNumSaveSlots>& slots) {
    if (!impl_) return;
    {
        std::lock_guard<std::mutex> lk(impl_->input_mtx);
        impl_->save_slots = slots;
    }
    if (!impl_->cfg.headless && impl_->overlay_ctrl) {
        @autoreleasepool {
            [impl_->overlay_ctrl refreshAll];
        }
    }
}

void Platform::set_overlay_status(const std::string& message) {
    if (!impl_) return;
    {
        std::lock_guard<std::mutex> lk(impl_->input_mtx);
        impl_->overlay_status = message;
    }
    if (!impl_->cfg.headless && impl_->overlay_ctrl) {
        @autoreleasepool {
            [impl_->overlay_ctrl refreshAll];
        }
    }
}

bool Platform::is_overlay_open() const {
    return impl_ && impl_->overlay_open.load(std::memory_order_acquire);
}

void Platform::set_overlay_open(bool open) {
    if (!impl_ || impl_->cfg.headless) return;
    @autoreleasepool {
        if (open) {
            if (!impl_->overlay_ctrl) {
                impl_->overlay_ctrl = [[Cod3OverlayController alloc] initWithState:impl_.get()];
            }
            if (impl_->overlay_ctrl) {
                [impl_->overlay_ctrl openOverlay];
            }
        } else {
            if (impl_->overlay_ctrl) {
                [impl_->overlay_ctrl closeOverlay];
            } else {
                impl_->overlay_open.store(false, std::memory_order_release);
            }
        }
    }
}

bool Platform::poll_overlay_command(OverlayCommand& out) {
    if (!impl_) return false;
    std::lock_guard<std::mutex> lk(impl_->input_mtx);
    if (impl_->overlay_cmds.empty()) return false;
    out = impl_->overlay_cmds.front();
    impl_->overlay_cmds.pop_front();
    return true;
}

bool Platform::start_audio(Spu2* spu2) {
    if (!impl_ || !impl_->cfg.enable_audio || !spu2) {
        return false;
    }
    stop_audio();

    AudioComponentDescription desc{};
    desc.componentType         = kAudioUnitType_Output;
    desc.componentSubType      = kAudioUnitSubType_DefaultOutput;
    desc.componentManufacturer = kAudioUnitManufacturer_Apple;

    AudioComponent comp = AudioComponentFindNext(nullptr, &desc);
    if (!comp) {
        log_msg(LogLevel::Warn, "audio", "CoreAudio default output component unavailable");
        return false;
    }

    AudioUnit au = nullptr;
    if (AudioComponentInstanceNew(comp, &au) != noErr || !au) {
        log_msg(LogLevel::Warn, "audio", "Failed to instantiate CoreAudio output unit");
        return false;
    }

    AudioStreamBasicDescription asbd{};
    asbd.mSampleRate       = static_cast<Float64>(SPU2_SAMPLE_RATE);
    asbd.mFormatID         = kAudioFormatLinearPCM;
    asbd.mFormatFlags      = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked;
    asbd.mFramesPerPacket  = 1;
    asbd.mChannelsPerFrame = 2;
    asbd.mBitsPerChannel   = 32;
    asbd.mBytesPerFrame    = 8;
    asbd.mBytesPerPacket   = 8;

    OSStatus st = AudioUnitSetProperty(au, kAudioUnitProperty_StreamFormat,
                                       kAudioUnitScope_Input, 0, &asbd, sizeof(asbd));
    if (st != noErr) {
        AudioComponentInstanceDispose(au);
        log_msg(LogLevel::Warn, "audio", "CoreAudio StreamFormat error: %d", static_cast<int>(st));
        return false;
    }

    AURenderCallbackStruct cb{};
    cb.inputProc       = &Impl::audio_render_cb;
    cb.inputProcRefCon = impl_.get();
    st = AudioUnitSetProperty(au, kAudioUnitProperty_SetRenderCallback,
                              kAudioUnitScope_Input, 0, &cb, sizeof(cb));
    if (st != noErr) {
        AudioComponentInstanceDispose(au);
        return false;
    }

    if (AudioUnitInitialize(au) != noErr) {
        AudioComponentInstanceDispose(au);
        return false;
    }

    impl_->audio_spu2 = spu2;
    impl_->audio_unit = au;
    impl_->audio_frames_out.store(0, std::memory_order_relaxed);
    impl_->audio_callbacks.store(0, std::memory_order_relaxed);
    impl_->audio_start_ns = now_ns();
    impl_->audio_active.store(true, std::memory_order_release);

    if (AudioOutputUnitStart(au) != noErr) {
        impl_->audio_active.store(false, std::memory_order_release);
        AudioUnitUninitialize(au);
        AudioComponentInstanceDispose(au);
        impl_->audio_unit = nullptr;
        return false;
    }

    log_msg(LogLevel::Info, "audio", "CoreAudio started at %u Hz stereo float32", SPU2_SAMPLE_RATE);
    return true;
}

void Platform::stop_audio() {
    if (!impl_ || !impl_->audio_unit) return;
    impl_->audio_active.store(false, std::memory_order_release);
    impl_->audio_quiesced.store(false, std::memory_order_release);
    AudioOutputUnitStop(impl_->audio_unit);
    AudioUnitUninitialize(impl_->audio_unit);
    AudioComponentInstanceDispose(impl_->audio_unit);
    impl_->audio_unit = nullptr;
    impl_->audio_spu2 = nullptr;
}

bool Platform::set_audio_quiesced(bool quiesced) {
    if (!impl_) return true;
    impl_->audio_quiesced.store(quiesced, std::memory_order_seq_cst);
    if (quiesced) {
        const uint64_t deadline = now_ns() + 200'000'000ULL;
        while (impl_->audio_in_callback.load(std::memory_order_acquire) > 0 && now_ns() < deadline) {
            std::this_thread::sleep_for(std::chrono::microseconds(200));
        }
        return impl_->audio_in_callback.load(std::memory_order_acquire) == 0;
    }
    return true;
}

double Platform::audio_output_hz() const {
    if (!impl_ || !impl_->audio_active.load(std::memory_order_relaxed)) {
        return 0.0;
    }
    const uint64_t elapsed_ns = now_ns() - impl_->audio_start_ns;
    if (elapsed_ns < 50'000'000ULL) return static_cast<double>(SPU2_SAMPLE_RATE);
    const double secs = static_cast<double>(elapsed_ns) * 1e-9;
    return static_cast<double>(impl_->audio_frames_out.load(std::memory_order_relaxed)) / secs;
}

uint64_t Platform::now_ns() noexcept {
    const mach_timebase_info_data_t tb = get_timebase();
    const uint64_t t = mach_absolute_time();
    if (tb.numer == tb.denom) return t;
    return static_cast<uint64_t>((static_cast<__uint128_t>(t) * tb.numer) / tb.denom);
}

double Platform::now_sec() noexcept {
    return static_cast<double>(now_ns()) * 1e-9;
}

void Platform::pace_frame(int target_hz) {
    if (!impl_ || target_hz <= 0) return;
    const uint64_t period_ns = static_cast<uint64_t>(1'000'000'000ULL / static_cast<uint64_t>(target_hz));
    const uint64_t target_ns = impl_->last_pace_ns + period_ns;
    uint64_t cur = now_ns();
    if (cur < target_ns) {
        const uint64_t remain = target_ns - cur;
        if (remain > 1'500'000ULL) {
            std::this_thread::sleep_for(std::chrono::nanoseconds(remain - 1'000'000ULL));
        }
        while ((cur = now_ns()) < target_ns) {
            __asm__ volatile("yield");
        }
    }
    impl_->last_pace_ns = (cur > target_ns + period_ns) ? cur : target_ns;
}

} // namespace cod3
