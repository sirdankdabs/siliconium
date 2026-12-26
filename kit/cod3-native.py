"""Apply Siliconium's title-specific hooks in a verified, private source tree."""
import subprocess
from pathlib import Path


def change(path, old, new, count=1):
    file = Path(path)
    source = file.read_text()
    if source.count(old) != count:
        raise RuntimeError(f"Unexpected native source revision in {path}")
    file.write_text(source.replace(old, new))


def apply_patch_series():
    """Apply modular, zero-fuzz unified patches under kit/cod3-patches/ in order."""
    patches_dir = Path(__file__).resolve().parent / "cod3-patches"
    patches = sorted(patches_dir.glob("*.patch"))
    required = {"01-cod3-unlock-mouse.patch", "02-arm64-neon.patch", "03-metal-gs.patch"}
    missing = required.difference(p.name for p in patches if p.is_file() and not p.is_symlink())
    if missing:
        raise RuntimeError("Missing native patches: " + ", ".join(sorted(missing)))
    for patch_file in patches:
        proc = subprocess.run(
            ["/usr/bin/patch", "-p1", "--batch", "--forward", "--no-backup-if-mismatch", "--fuzz=0", "-i", str(patch_file)],
            capture_output=True,
            text=True,
        )
        if proc.returncode != 0:
            raise RuntimeError(
                f"Failed to apply {patch_file.name}:\n{proc.stdout}{proc.stderr}"
            )


window = "host/window.cpp"

# Disable macOS pointer acceleration / HiDPI scaling on relative mouse deltas.
change(
    window,
    "if (SDL_Init(SDL_INIT_VIDEO | SDL_INIT_AUDIO | SDL_INIT_GAMECONTROLLER) != 0) {",
    """SDL_SetHint(SDL_HINT_MOUSE_RELATIVE_SCALING, "0");
    SDL_SetHint(SDL_HINT_MOUSE_RELATIVE_SYSTEM_SCALE, "0");
    SDL_SetHint(SDL_HINT_MOUSE_RELATIVE_MODE_WARP, "0");
    if (SDL_Init(SDL_INIT_VIDEO | SDL_INIT_AUDIO | SDL_INIT_GAMECONTROLLER) != 0) {""",
)

# High-polling-rate mouse hygiene: sample every 8 ms (matches 125 Hz mice /
# Bluetooth trackpads cleanly without alternating empty bins), remove 50/50 EMA
# smoothing so stationary ticks zero immediately, discard stale backlog across
# >100 ms hitches/pauses, and ignore motion unless relative capture is active.
change(
    window,
    """    if (dt >= 16) {
        g_mouse_vx = g_mouse_vx * 0.5 + 0.5 * g_mouse_sum_x / dt;
        g_mouse_vy = g_mouse_vy * 0.5 + 0.5 * g_mouse_sum_y / dt;
        g_mouse_sum_x = g_mouse_sum_y = 0;
        g_mouse_sample = now;
    }""",
    """    if (dt >= 8) {
        if (dt > 100) {
            g_mouse_vx = g_mouse_vy = 0.0;
        } else {
            g_mouse_vx = static_cast<double>(g_mouse_sum_x) / static_cast<double>(dt);
            g_mouse_vy = static_cast<double>(g_mouse_sum_y) / static_cast<double>(dt);
        }
        g_mouse_sum_x = g_mouse_sum_y = 0;
        g_mouse_sample = now;
    }""",
)
change(
    window,
    """if ((SDL_GetRelativeMouseMode() == SDL_TRUE) != want) SDL_SetRelativeMouseMode(want ? SDL_TRUE : SDL_FALSE);
    g_mouse_sum_x = g_mouse_sum_y = 0;
    g_mouse_vx = g_mouse_vy = 0.0;""",
    """if ((SDL_GetRelativeMouseMode() == SDL_TRUE) != want) SDL_SetRelativeMouseMode(want ? SDL_TRUE : SDL_FALSE);
    const bool focused = g_window && !g_menu.is_open() && (SDL_GetWindowFlags(g_window) & SDL_WINDOW_INPUT_FOCUS);
    SDL_ShowCursor(focused ? SDL_DISABLE : SDL_ENABLE);
    g_mouse_sum_x = g_mouse_sum_y = 0;
    g_mouse_vx = g_mouse_vy = 0.0;
    g_mouse_sample = SDL_GetTicks();""",
)
change(
    window,
    "if (e.type == SDL_MOUSEMOTION && g_keys.mouse_stick)",
    "if (e.type == SDL_MOUSEMOTION && g_keys.mouse_stick && SDL_GetRelativeMouseMode())",
)

# Configurable controller radial deadzone and rumble toggle.
change(
    window,
    """void stick(SDL_GameController *pad, SDL_GameControllerAxis ax, SDL_GameControllerAxis ay, std::uint8_t &x, std::uint8_t &y) {
    std::uint8_t px, py;
    stick_map::to_bytes(SDL_GameControllerGetAxis(pad, ax), SDL_GameControllerGetAxis(pad, ay), px, py);""",
    """void stick(SDL_GameController *pad, SDL_GameControllerAxis ax, SDL_GameControllerAxis ay, std::uint8_t &x, std::uint8_t &y) {
    const auto parse_ascii = [](const std::string &v) -> double {
        const char *s = v.c_str();
        while (*s == ' ' || *s == '\\t') ++s;
        double val = 0.0;
        bool any = false;
        while (*s >= '0' && *s <= '9') { val = val * 10.0 + (*s++ - '0'); any = true; }
        if (*s == '.') {
            ++s;
            double sc = 0.1;
            while (*s >= '0' && *s <= '9') { val += (*s++ - '0') * sc; sc *= 0.1; any = true; }
        }
        return any && std::isfinite(val) ? val : 0.0;
    };
    static const double dz = std::clamp(parse_ascii(ps2::os::env("SIL_COD3_STICK_DEADZONE")), 0.0, 0.35);
    int rx = SDL_GameControllerGetAxis(pad, ax), ry = SDL_GameControllerGetAxis(pad, ay);
    if (dz > 0.0) {
        const double mag = std::hypot(static_cast<double>(rx), static_cast<double>(ry)) / 32768.0;
        if (mag <= dz) {
            rx = 0;
            ry = 0;
        } else {
            const double rescaled = std::min(1.0, (mag - dz) / (1.0 - dz)) / mag;
            rx = static_cast<int>(std::clamp(std::lround(rx * rescaled), -32768L, 32767L));
            ry = static_cast<int>(std::clamp(std::lround(ry * rescaled), -32768L, 32767L));
        }
    }
    std::uint8_t px, py;
    stick_map::to_bytes(rx, ry, px, py);""",
)
change(
    window,
    """SDL_GameController *pad = g_pads[port];
    if (!pad) return;
    const std::uint16_t motors = ps2::pad_rumble(port);""",
    """SDL_GameController *pad = g_pads[port];
    static const bool rumbleEnabled = ps2::os::env("SIL_COD3_RUMBLE") != "0";
    if (!pad || !rumbleEnabled) return;
    const std::uint16_t motors = ps2::pad_rumble(port);""",
)

# Track explicit F11 windowed toggles so focus-return can safely restore
# desktop fullscreen if macOS dropped it across a Space or app switch, and
# keep Metal drawable dimensions synchronized across fullscreen/display changes.
change(
    window,
    """void toggle_fullscreen() {
    const bool full = SDL_GetWindowFlags(g_window) & SDL_WINDOW_FULLSCREEN;
    SDL_SetWindowFullscreen(g_window, full ? 0 : SDL_WINDOW_FULLSCREEN_DESKTOP);
}""",
    """bool g_user_windowed = false;

bool cod3_fullscreen_wanted() {
    const char *fs = SDL_getenv("SIL_COD3_FULLSCREEN");
    return fs && fs[0] == '1' && !fs[1];
}

double cod3_aspect_env() {
    const std::string v = ps2::os::env("SIL_COD3_ASPECT");
    const char *s = v.c_str();
    while (*s == ' ' || *s == '\\t') ++s;
    double val = 0.0;
    bool any = false;
    while (*s >= '0' && *s <= '9') { val = val * 10.0 + (*s++ - '0'); any = true; }
    if (*s == '.') {
        ++s;
        double sc = 0.1;
        while (*s >= '0' && *s <= '9') { val += (*s++ - '0') * sc; sc *= 0.1; any = true; }
    }
    return any && std::isfinite(val) ? val : 0.0;
}

void sync_window_size() {
    if (!g_gpu_present || !g_window) return;
    int w = 0, h = 0;
    SDL_GetWindowSizeInPixels(g_window, &w, &h);
    if (w > 0 && h > 0) ps2::resize_window(static_cast<std::uint32_t>(w), static_cast<std::uint32_t>(h));
}

void toggle_fullscreen() {
    const bool full = SDL_GetWindowFlags(g_window) & SDL_WINDOW_FULLSCREEN;
    g_user_windowed = full;
    SDL_SetWindowFullscreen(g_window, full ? 0 : SDL_WINDOW_FULLSCREEN_DESKTOP);
    sync_window_size();
}""",
)

# Guarantee Cmd+Q flushes the memory card and exits cleanly even when relative
# mouse capture or borderless fullscreen intercepts Cocoa menu key equivalents.
change(
    window,
    'close_menu("the window was closed");  // a game that waits for the menu must go on to see the halt\n        }',
    """close_menu("the window was closed");  // a game that waits for the menu must go on to see the halt
        }
        if (e.type == SDL_KEYDOWN && !e.key.repeat &&
            e.key.keysym.sym == SDLK_q &&
            (e.key.keysym.mod & KMOD_GUI) &&
            !(e.key.keysym.mod & (KMOD_SHIFT | KMOD_CTRL | KMOD_ALT))) {
            ps2::flush_memory_card();
            ps2::halt("Cmd+Q");
            close_menu("Cmd+Q");
            continue;
        }""",
)

# Use the native window loop so Cmd+Tab keeps working while paused.
# Only unpause a menu that Siliconium opened itself, and restore cursor / fullscreen.
anchor = "if (menu_event(e)) continue;"
change(window, anchor, """
        static bool resumeOnFocus = false;
        if (e.type == SDL_WINDOWEVENT && e.window.event == SDL_WINDOWEVENT_FOCUS_LOST) {
            if (!(SDL_GetWindowFlags(g_window) & SDL_WINDOW_INPUT_FOCUS) &&
                !g_menu.is_open() && !SDL_getenv("PS2_WINDOW_HIDDEN")) {
                open_menu("Siliconium focus loss");
                resumeOnFocus = true;
            }
            apply_mouse_mode();
        }
        if (e.type == SDL_WINDOWEVENT && e.window.event == SDL_WINDOWEVENT_FOCUS_GAINED) {
            if (!g_user_windowed && cod3_fullscreen_wanted() &&
                !(SDL_GetWindowFlags(g_window) & SDL_WINDOW_FULLSCREEN)) {
                SDL_SetWindowFullscreen(g_window, SDL_WINDOW_FULLSCREEN_DESKTOP);
            }
            sync_window_size();
            if (resumeOnFocus) close_menu("Siliconium focus return");
            resumeOnFocus = false;
            apply_mouse_mode();
        }
        """ + anchor)

# Synchronize drawable dimensions on resize, display/DPI switch, and restore.
change(
    window,
    """        if (e.type == SDL_WINDOWEVENT && e.window.event == SDL_WINDOWEVENT_SIZE_CHANGED && g_gpu_present) {
            int w = 0, h = 0;
            SDL_GetWindowSizeInPixels(g_window, &w, &h);
            ps2::resize_window(static_cast<std::uint32_t>(w), static_cast<std::uint32_t>(h));
        }
        if (e.type == SDL_WINDOWEVENT && (e.window.event == SDL_WINDOWEVENT_SIZE_CHANGED || e.window.event == SDL_WINDOWEVENT_EXPOSED) && g_overlay_on)
            menu_paint();  // the panel for the new size""",
    """        if (e.type == SDL_WINDOWEVENT &&
            (e.window.event == SDL_WINDOWEVENT_SIZE_CHANGED || e.window.event == SDL_WINDOWEVENT_RESIZED ||
             e.window.event == SDL_WINDOWEVENT_DISPLAY_CHANGED || e.window.event == SDL_WINDOWEVENT_RESTORED)) {
            sync_window_size();
            if (g_overlay_on) menu_paint();  // the panel for the new size
        }
        if (e.type == SDL_WINDOWEVENT && e.window.event == SDL_WINDOWEVENT_EXPOSED && g_overlay_on)
            menu_paint();  // the panel for the new size""",
)

# Respect ultrawide SIL_COD3_ASPECT in the SDL fallback presenter and initial windowed size.
change(
    window,
    "SDL_RenderSetLogicalSize(g_renderer, static_cast<int>(w), static_cast<int>(w) * (tex_wide ? 9 : 3) / (tex_wide ? 16 : 4));",
    """const double wide_aspect = std::clamp(cod3_aspect_env(), 16.0 / 9.0, 32.0 / 9.0);
        const int logical_h = tex_wide ? std::max(1, static_cast<int>(std::lround(static_cast<double>(w) / wide_aspect))) : static_cast<int>(w) * 3 / 4;
        SDL_RenderSetLogicalSize(g_renderer, static_cast<int>(w), logical_h);""",
)
change(
    window,
    "g_window = SDL_CreateWindow(initial_title.c_str(), SDL_WINDOWPOS_CENTERED, SDL_WINDOWPOS_CENTERED, ps2::g_options.widescreen ? 1280 : 960, 720, flags);",
    """int win_w = ps2::g_options.widescreen ? 1280 : 960, win_h = 720;
    if (ps2::g_options.widescreen) {
        const double aspect = cod3_aspect_env();
        if (aspect > 16.0 / 9.0 + 0.01 && aspect <= 32.0 / 9.0 + 0.01) {
            win_w = static_cast<int>(std::lround(win_h * aspect));
            SDL_Rect usable{};
            if (SDL_GetDisplayUsableBounds(0, &usable) == 0 && usable.w > 0 && win_w > usable.w * 9 / 10) {
                win_w = std::max(960, usable.w * 9 / 10);
                win_h = std::max(360, static_cast<int>(std::lround(win_w / aspect)));
            }
        }
    }
    g_window = SDL_CreateWindow(initial_title.c_str(), SDL_WINDOWPOS_CENTERED, SDL_WINDOWPOS_CENTERED, win_w, win_h, flags);""",
)

# The launcher owns the screen mode. The menu can still change it during
# play, but an old keys.ini setting must not override the next launch.
change(window, "} else if (g_keys.widescreen >= 0) {",
       '} else if (g_keys.widescreen >= 0 && !SDL_getenv("SIL_COD3_SCREEN")) {')

# Frame-divisor conditions from the upstream PCSX2 patches (asasega &
# Gabominated for SLUS-21426 and PeterDelta for SLES-54167). Applying them
# from the native frame callback preserves the conditional cutscene branch.
anchor = "if (g_other_program) return;   // the patches"
change("runtime/src/system.cpp", anchor, """if (!boot && !g_other_program) {
        static const auto timing = os::env("SIL_COD3_TIMING");
        if (timing == "SLUS-21426_5E843024") {
            st32(0x0053CF04, ld16(0x00543176) == 1 ? 2 : 1);
        } else if (timing == "SLES-54167_247F025E") {
            st8(0x0053CF84, 2);
            if (ld16(0x00479D0C) == 1) st32(0x0053CF84, 1);
        }
    }
    """ + anchor)

# Locale-independent ASCII double parser for runtime aspect ratio env vars.
change(
    "runtime/src/gs/gpu/gpu.cpp",
    "extern const char kGsShader[];\nextern const char kBlitShader[];",
    """extern const char kGsShader[];
extern const char kBlitShader[];

namespace {
double cod3_ascii_double(const char *s, double fallback = 0.0) {
    if (!s) return fallback;
    while (*s == ' ' || *s == '\\t' || *s == '\\n' || *s == '\\r') ++s;
    bool neg = false;
    if (*s == '-' || *s == '+') neg = (*s++ == '-');
    double val = 0.0;
    bool any = false;
    while (*s >= '0' && *s <= '9') { val = val * 10.0 + (*s++ - '0'); any = true; }
    if (*s == '.') {
        ++s;
        double scale = 0.1;
        while (*s >= '0' && *s <= '9') { val += (*s++ - '0') * scale; scale *= 0.1; any = true; }
    }
    if (!any) return fallback;
    if (*s == 'e' || *s == 'E') {
        ++s;
        bool eneg = false;
        if (*s == '-' || *s == '+') eneg = (*s++ == '-');
        int exp = 0;
        bool eany = false;
        while (*s >= '0' && *s <= '9') { if (exp < 1000) exp = exp * 10 + (*s - '0'); ++s; eany = true; }
        if (!eany) return fallback;
        val *= std::pow(10.0, eneg ? -exp : exp);
    }
    return std::isfinite(val) ? (neg ? -val : val) : fallback;
}
}""",
)

# Adapt the Metal viewport and shader output resolution together.
anchor = "const float aspect = g_options.widescreen ? 16.0f / 9.0f :"
change("runtime/src/gs/gpu/gpu.cpp", anchor, """static const bool fillScreen = os::env("SIL_COD3_FILL") == "1";
    static const float wideAspect = std::clamp(float(cod3_ascii_double(os::env("SIL_COD3_ASPECT").c_str())), 16.f/9, 32.f/9);
    const float aspect = fillScreen && g_surface_height ?
        float(g_surface_width) / float(g_surface_height) : g_options.widescreen ? wideAspect :""", 4)

# Apply the title's timing and input hooks, NEON kernels, then MetalGS.
apply_patch_series()
