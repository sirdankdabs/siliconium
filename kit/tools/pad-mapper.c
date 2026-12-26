/* Siliconium: pad-mapper.exe, controller support for the Steam Library's games
 * that have none on PC (Call of Duty 1, 2, 4, World at War, Modern Warfare 2
 * and 3, Black Ops). It reads the controller through XInput (all 4 slots with
 * drift-resistant activity selection) with automatic Wine-accurate WinMM
 * fallback (PlayStation DS3/DS4/DualSense/3rd-party, Nintendo Switch, Logitech
 * D-mode, Xbox/8BitDo/Stadia, and generic HID pads) and plays it as keyboard
 * and mouse into the game, with SendInput: the game files are not touched, and
 * the keyboard and mouse keep working alongside.
 *
 * Console layout, with the games' default PC bindings:
 *   left stick     move (W A S D)          right stick   aim (mouse), curved
 *   RT / LT        fire / aim down sights  RB / LB       frag (G) / special (4)
 *   A              jump (Space)            B             crouch (C), hold: prone (Ctrl)
 *   X              reload (R) and use (F)  Y             next weapon (mouse wheel)
 *   L3             sprint (Shift)          R3            melee (V)
 *   D-pad          up: night vision / 1 (N, 1), left 3, right 5, down 2
 *   Start          menu (Esc)              Back          scores / objectives (Tab)
 *   In menus the right stick moves the pointer and RT clicks.
 *
 *   pad-mapper.exe <seconds> [keys [q3 [cod1-mp]]|ads-key]   runs that long (the app ends it with the game)
 *
 * keys (Call of Duty 4, Modern Warfare 2 and 3): every button holds a numpad
 * key of its own, which launch.sh binds in the game's settings to the exact
 * command (steam-games.sh, steam_pad_binds), so the result never depends on
 * the player's keyboard bindings (Modern Warfare 2 binds melee to E and the
 * weapon switch to 1, Call of Duty 4 to V and the mouse wheel):
 *   A  KP_5 +gostand          B  KP_END togglecrouch, held: KP_DOWNARROW toggleprone
 *   X  KP_PGDN +usereload     Y  KP_LEFTARROW weapnext
 *   LB KP_RIGHTARROW +smoke   RB KP_HOME +frag      LT KP_INS +speed_throw
 *   L3 KP_UPARROW +breath_sprint                    R3 KP_PGUP +melee
 *   D-pad up/down/left/right KP_DEL/KP_MINUS/KP_PLUS/KP_STAR +actionslot 1/2/3/4
 * Start, Back, the sticks and RT stay as below. Numpad scan codes without
 * the extended flag: the games read the scan code (KP_INS, not INS).
 *
 * keys q3 (Call of Duty): the same keys, and X also holds F11: the game has
 * no "+usereload", so launch.sh binds X's numpad key to
 * "+reload" and F11 to "+activate" (the other commands differ too, see
 * steam_pad_binds). Only CoD1 Multiplayer adds cod1-mp for its look curve.
 *
 * ads-key: LT holds numpad 0 (KP_INS), which launch.sh binds to "+speed_throw"
 * (aim while held): the games bind the right mouse button to toggle aiming,
 * which a trigger should not do. ads-toggle (a first start, before the game has
 * saved its bindings): LT clicks the right mouse button on press and on
 * release, so the toggle follows the trigger. Without either LT is the right
 * mouse button.
 *
 * Build in kit/tools: i686-w64-mingw32-gcc -std=c11 -O2 -Wall -static -s -mwindows -Wl,--no-insert-timestamp -o ../payload/steam/pad-mapper.exe pad-mapper.c -luser32 -lwinmm
 */
#include <windows.h>
#include <mmsystem.h>
#include <math.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <wctype.h>
#include "cod1-mp-stick.h"

typedef struct { WORD buttons; BYTE lt, rt; SHORT lx, ly, rx, ry; } PAD;
typedef struct { DWORD packet; PAD pad; } PADSTATE;
typedef DWORD (WINAPI *GETSTATE)(DWORD, PADSTATE *);
typedef UINT (WINAPI *JOYGETNUMDEVS)(void);
typedef MMRESULT (WINAPI *JOYGETDEVCAPSW)(UINT_PTR, LPJOYCAPSW, UINT);
typedef MMRESULT (WINAPI *JOYGETPOSEX)(UINT, LPJOYINFOEX);

#define B_UP 0x0001
#define B_DOWN 0x0002
#define B_LEFT 0x0004
#define B_RIGHT 0x0008
#define B_START 0x0010
#define B_BACK 0x0020
#define B_L3 0x0040
#define B_R3 0x0080
#define B_LB 0x0100
#define B_RB 0x0200
#define B_A 0x1000
#define B_B 0x2000
#define B_X 0x4000
#define B_Y 0x8000

/* scan codes (set 1): DirectInput reads these */
enum { SC_ESC = 0x01, SC_1 = 0x02, SC_2 = 0x03, SC_3 = 0x04, SC_4 = 0x05, SC_5 = 0x06, SC_TAB = 0x0F,
       SC_W = 0x11, SC_R = 0x13, SC_A = 0x1E, SC_S = 0x1F, SC_D = 0x20, SC_F = 0x21, SC_G = 0x22,
       SC_KP0 = 0x52, SC_KP1 = 0x4F, SC_KP2 = 0x50, SC_KP3 = 0x51, SC_KP4 = 0x4B, SC_KP5 = 0x4C,
       SC_KP6 = 0x4D, SC_KP7 = 0x47, SC_KP8 = 0x48, SC_KP9 = 0x49, SC_KPDEL = 0x53, SC_KPMINUS = 0x4A,
       SC_KPPLUS = 0x4E, SC_KPSTAR = 0x37, SC_CTRL = 0x1D, SC_SHIFT = 0x2A, SC_C = 0x2E, SC_V = 0x2F, SC_N = 0x31, SC_SPACE = 0x39, SC_F11 = 0x57 };

static void key(WORD scan, int down)
{
    INPUT in = { 0 };
    in.type = INPUT_KEYBOARD;
    /* the virtual key and the scan code both: Wine's keyboard state, window
       messages and DirectInput then agree (a scan code alone lost releases) */
    in.ki.wVk = (WORD)MapVirtualKeyW(scan, MAPVK_VSC_TO_VK);
    in.ki.wScan = scan;
    in.ki.dwFlags = down ? 0 : KEYEVENTF_KEYUP;
    SendInput(1, &in, sizeof in);
}
static void mouse(DWORD flags, LONG dx, LONG dy, DWORD data)
{
    INPUT in = { 0 };
    in.type = INPUT_MOUSE;
    in.mi.dx = dx; in.mi.dy = dy; in.mi.mouseData = data; in.mi.dwFlags = flags;
    SendInput(1, &in, sizeof in);
}

/* a key held while a condition holds. A release the mapper makes is sent
   once more 150 ms later (Wine could lose it); keys the player presses on the
   keyboard are never touched. */
#define MAXKEYS 32
static struct { WORD scan; DWORD at; } again[MAXKEYS];
static void release_again(WORD scan)
{
    for (int i = 0; i < MAXKEYS; i++)
        if (!again[i].scan || again[i].scan == scan) { again[i].scan = scan; again[i].at = GetTickCount() + 150; return; }
}
static void hold(int *was, int now, WORD scan)
{
    if (now == *was) return;
    /* pressed again before its second release was sent: that release would
       let go of a key held now (the player stopped with the stick pushed) */
    if (now) for (int i = 0; i < MAXKEYS; i++) if (again[i].scan == scan) again[i].scan = 0;
    key(scan, now);
    *was = now;
    if (!now) release_again(scan);
}
static void releases_due(const int *held_w, const int *held_a, const int *held_s, const int *held_d)
{
    (void)held_w; (void)held_a; (void)held_s; (void)held_d;
    DWORD now = GetTickCount();
    for (int i = 0; i < MAXKEYS; i++)
        if (again[i].scan && (LONG)(now - again[i].at) >= 0) { key(again[i].scan, 0); again[i].scan = 0; }
}

static double axis(SHORT v, double dead)
{
    double a = v / 32767.0;
    if (a > 1) a = 1;
    if (a < -1) a = -1;
    double m = fabs(a);
    if (m < dead) return 0;
    m = (m - dead) / (1 - dead);
    return a < 0 ? -m : m;
}

/* --- Universal multi-slot XInput + Wine-accurate WinMM fallback --- */
static JOYGETNUMDEVS p_joyGetNumDevs = NULL;
static JOYGETDEVCAPSW p_joyGetDevCapsW = NULL;
static JOYGETPOSEX p_joyGetPosEx = NULL;

static int load_system_winmm(void)
{
    wchar_t path[MAX_PATH];
    HMODULE m = NULL;
    UINT n = GetSystemDirectoryW(path, MAX_PATH);
    if (n && n + 12 < MAX_PATH) {
        if (path[n - 1] != L'\\') path[n++] = L'\\';
        wcscpy(path + n, L"winmm.dll");
        m = LoadLibraryW(path);
    }
    if (!m) m = GetModuleHandleW(L"winmm.dll");
    if (!m) m = LoadLibraryW(L"winmm.dll");
    if (!m) return 0;
    p_joyGetNumDevs = (JOYGETNUMDEVS)GetProcAddress(m, "joyGetNumDevs");
    p_joyGetDevCapsW = (JOYGETDEVCAPSW)GetProcAddress(m, "joyGetDevCapsW");
    p_joyGetPosEx = (JOYGETPOSEX)GetProcAddress(m, "joyGetPosEx");
    return p_joyGetNumDevs && p_joyGetDevCapsW && p_joyGetPosEx;
}

static int pad_stick_delta(const PAD *cur, const PAD *base, int thresh)
{
    return abs((int)cur->lx - (int)base->lx) > thresh ||
           abs((int)cur->ly - (int)base->ly) > thresh ||
           abs((int)cur->rx - (int)base->rx) > thresh ||
           abs((int)cur->ry - (int)base->ry) > thresh;
}

static int pad_delta_activity(const PAD *cur, const PAD *base, int has_base)
{
    if (!has_base) {
        return cur->buttons != 0 || cur->lt > 128 || cur->rt > 128 ||
               abs((int)cur->lx) > 16000 || abs((int)cur->ly) > 16000 ||
               abs((int)cur->rx) > 16000 || abs((int)cur->ry) > 16000;
    }
    WORD fresh_btn = (WORD)(cur->buttons & ~base->buttons);
    int fresh_trig = (cur->lt > 64 && abs((int)cur->lt - (int)base->lt) > 36) ||
                     (cur->rt > 64 && abs((int)cur->rt - (int)base->rt) > 36);
    return fresh_btn != 0 || fresh_trig || pad_stick_delta(cur, base, 8000);
}

static int pad_active_from_base(const PAD *cur, const PAD *base, int stick_thresh)
{
    return cur->buttons != 0 ||
           (cur->lt > 30 && (base->lt <= 30 || abs((int)cur->lt - (int)base->lt) > 24)) ||
           (cur->rt > 30 && (base->rt <= 30 || abs((int)cur->rt - (int)base->rt) > 24)) ||
           pad_stick_delta(cur, base, stick_thresh);
}

typedef struct {
    int slot;
    DWORD next_scan;
    PAD base[4];
    int has_base[4];
} XInputSel;

static int xinput_sel_poll(XInputSel *sel, GETSTATE get, DWORD now, PADSTATE *out)
{
    memset(out, 0, sizeof *out);
    if (!get) return 0;
    if (sel->slot >= 0 && get((DWORD)sel->slot, out) == 0) {
        int s = sel->slot;
        if (!sel->has_base[s]) { sel->base[s] = out->pad; sel->has_base[s] = 1; }
        if (pad_active_from_base(&out->pad, &sel->base[s], 6500)) return 1;
        if ((LONG)(now - sel->next_scan) < 0) return 1;
        sel->next_scan = now + 100;
        for (int i = 0; i < 4; i++) {
            if (i == s) continue;
            PADSTATE alt;
            if (get((DWORD)i, &alt) != 0) { sel->has_base[i] = 0; continue; }
            int act = pad_delta_activity(&alt.pad, &sel->base[i], sel->has_base[i]);
            if (!sel->has_base[i]) { sel->base[i] = alt.pad; sel->has_base[i] = 1; }
            if (act) {
                sel->slot = i;
                *out = alt;
                return 1;
            }
        }
        return 1;
    }
    int immediate = sel->slot >= 0;
    if (sel->slot >= 0 && sel->slot < 4) sel->has_base[sel->slot] = 0;
    sel->slot = -1;
    if (!immediate && (LONG)(now - sel->next_scan) < 0) return 0;
    sel->next_scan = now + 250;
    int first = -1;
    PADSTATE first_st;
    memset(&first_st, 0, sizeof first_st);
    for (int i = 0; i < 4; i++) {
        PADSTATE cand;
        if (get((DWORD)i, &cand) != 0) { sel->has_base[i] = 0; continue; }
        if (first < 0) { first = i; first_st = cand; }
        int act = pad_delta_activity(&cand.pad, &sel->base[i], sel->has_base[i]);
        if (!sel->has_base[i]) { sel->base[i] = cand.pad; sel->has_base[i] = 1; }
        if (act) {
            sel->slot = i;
            *out = cand;
            return 1;
        }
    }
    if (first >= 0) {
        sel->slot = first;
        *out = first_st;
        return 1;
    }
    return 0;
}

static int wcontains_ci(const wchar_t *hay, const wchar_t *needle)
{
    if (!hay || !needle || !*needle) return 0;
    for (const wchar_t *h = hay; *h; h++) {
        const wchar_t *a = h, *b = needle;
        while (*a && *b && towlower(*a) == towlower(*b)) { a++; b++; }
        if (!*b) return 1;
    }
    return 0;
}

static int is_xinput_winmm_caps(const JOYCAPSW *c)
{
    int hasZ = (c->wCaps & JOYCAPS_HASZ) != 0;
    int hasR = (c->wCaps & JOYCAPS_HASR) != 0;
    int hasU = (c->wCaps & JOYCAPS_HASU) != 0;
    int hasV = (c->wCaps & JOYCAPS_HASV) != 0;
    return hasZ && hasR && hasU && !hasV && c->wNumAxes <= 5 && c->wNumButtons >= 8 && c->wNumButtons <= 16;
}

static int is_ps4_vendor(WORD vid, WORD pid)
{
    switch (vid) {
        case 0x054Cu: return pid != 0x0268u;
        case 0x044Fu: case 0x0738u: case 0x0C12u: case 0x0E6Fu: case 0x0F0Du:
        case 0x1038u: case 0x11C0u: case 0x146Bu: case 0x1F4Fu: case 0x20BCu:
        case 0x20D6u: case 0x2563u: case 0x25F0u: case 0x2C22u: case 0x2E95u:
        case 0x2F24u: case 0x3285u: case 0x7545u: case 0x9886u:
            return 1;
        case 0x1532u:
            return pid == 0x0401u || (pid >= 0x1000u && pid <= 0x101Fu);
        default:
            return 0;
    }
}

enum { FAM_XBOX = 0, FAM_SONY = 1, FAM_DS3 = 2, FAM_NINTENDO = 3, FAM_LOGITECH = 4 };
enum { SIX_SONY = 0, SIX_XINPUT = 1, SIX_SDL = 2 };

static int classify_winmm_caps(const JOYCAPSW *c)
{
    if (is_xinput_winmm_caps(c)) return FAM_XBOX;
    if (c->wMid == 0x054Cu && c->wPid == 0x0268u) return FAM_DS3;
    if (c->wMid == 0x18D1u && c->wPid == 0x9400u) return FAM_XBOX;
    int sixDs4 = (c->wCaps & (JOYCAPS_HASZ | JOYCAPS_HASR | JOYCAPS_HASU | JOYCAPS_HASV)) ==
                     (JOYCAPS_HASZ | JOYCAPS_HASR | JOYCAPS_HASU | JOYCAPS_HASV) &&
                 c->wNumButtons >= 13;
    if (c->wMid == 0x054Cu || (sixDs4 && is_ps4_vendor(c->wMid, c->wPid)) ||
        wcontains_ci(c->szPname, L"dualsense") || wcontains_ci(c->szPname, L"dualshock") ||
        wcontains_ci(c->szPname, L"wireless controller") || wcontains_ci(c->szPname, L"playstation") ||
        wcontains_ci(c->szPname, L"ps4") || wcontains_ci(c->szPname, L"ps5"))
        return FAM_SONY;
    if (c->wMid == 0x057Eu || wcontains_ci(c->szPname, L"pro controller") ||
        wcontains_ci(c->szPname, L"joy-con") || wcontains_ci(c->szPname, L"nintendo"))
        return FAM_NINTENDO;
    if (c->wMid == 0x046Du &&
        (c->wPid == 0xC216u || c->wPid == 0xC218u || c->wPid == 0xC219u ||
         (c->wNumButtons >= 12 &&
          (wcontains_ci(c->szPname, L"dual action") || wcontains_ci(c->szPname, L"rumblepad") ||
           wcontains_ci(c->szPname, L"f310") || wcontains_ci(c->szPname, L"f510") ||
           wcontains_ci(c->szPname, L"f710")))))
        return FAM_LOGITECH;
    return FAM_XBOX;
}

typedef struct {
    int valid;
    DWORD z0, r0, u0, v0;
    int six_mode;
} WinmmBase;

static double axis_unit(DWORD val, DWORD lo, DWORD hi)
{
    if (hi <= lo) { lo = 0; hi = 65535; }
    double t = (double)((int64_t)val - (int64_t)lo) / (double)(hi - lo);
    if (t < 0.0) t = 0.0;
    if (t > 1.0) t = 1.0;
    return t;
}

static SHORT norm_axis_w(DWORD val, DWORD lo, DWORD hi, int inv)
{
    double t = axis_unit(val, lo, hi);
    if (inv) t = 1.0 - t;
    long s = lround((t * 2.0 - 1.0) * 32767.0);
    if (s < -32767) s = -32767;
    if (s > 32767) s = 32767;
    return (SHORT)s;
}

static BYTE norm_trig_base(DWORD val, DWORD lo, DWORD hi, DWORD rest, int has_base)
{
    double t = axis_unit(val, lo, hi);
    if (!has_base) {
        long s = lround(t * 255.0);
        return (BYTE)(s < 0 ? 0 : s > 255 ? 255 : s);
    }
    double tr = axis_unit(rest, lo, hi);
    double d = 0.0;
    if (tr <= 0.15) {
        if (t <= tr + 0.02) return 0;
        double span = 1.0 - tr;
        if (span < 0.05) span = 0.05;
        d = (t - tr) / span;
    } else if (tr >= 0.85) {
        if (t >= tr - 0.02) return 0;
        double span = tr < 0.05 ? 0.05 : tr;
        d = (tr - t) / span;
    } else if (tr >= 0.35 && tr <= 0.65) {
        double dist = fabs(t - tr);
        if (dist <= 0.06) return 0;
        double span = tr < (1.0 - tr) ? tr : (1.0 - tr);
        if (span < 0.11) span = 0.11;
        d = (dist - 0.06) / (span - 0.06);
    } else {
        d = t;
    }
    long s = lround(d * 255.0);
    return (BYTE)(s < 0 ? 0 : s > 255 ? 255 : s);
}

static PAD translate_winmm_pad(const JOYCAPSW *c, const JOYINFOEX *ji, WinmmBase *b)
{
    PAD out;
    memset(&out, 0, sizeof out);
    int fam = classify_winmm_caps(c);
    out.lx = norm_axis_w(ji->dwXpos, c->wXmin, c->wXmax, 0);
    out.ly = norm_axis_w(ji->dwYpos, c->wYmin, c->wYmax, 1);

    int hasZ = (c->wCaps & JOYCAPS_HASZ) != 0;
    int hasR = (c->wCaps & JOYCAPS_HASR) != 0;
    int hasU = (c->wCaps & JOYCAPS_HASU) != 0;
    int hasV = (c->wCaps & JOYCAPS_HASV) != 0;

    if (b && !b->valid) {
        b->z0 = ji->dwZpos; b->r0 = ji->dwRpos; b->u0 = ji->dwUpos; b->v0 = ji->dwVpos;
        b->six_mode = SIX_SONY;
        if (hasZ && hasR && hasU && hasV && fam != FAM_SONY && fam != FAM_DS3) {
            double tz = axis_unit(ji->dwZpos, c->wZmin, c->wZmax);
            double tr = axis_unit(ji->dwRpos, c->wRmin, c->wRmax);
            double tu = axis_unit(ji->dwUpos, c->wUmin, c->wUmax);
            double tv = axis_unit(ji->dwVpos, c->wVmin, c->wVmax);
            int cz = tz >= 0.35 && tz <= 0.65, ez = tz <= 0.15 || tz >= 0.85;
            int er = tr <= 0.15 || tr >= 0.85;
            int cu = tu >= 0.35 && tu <= 0.65, eu = tu <= 0.15 || tu >= 0.85;
            int cv = tv >= 0.35 && tv <= 0.65;
            if (ez && er && cu && cv) b->six_mode = SIX_XINPUT;
            else if (cz && er && eu && cv) b->six_mode = SIX_SDL;
        }
        b->valid = 1;
    }

    int use_base = b && b->valid;
    if (fam == FAM_XBOX && hasZ && hasR && hasU && !hasV) {
        out.rx = norm_axis_w(ji->dwUpos, c->wUmin, c->wUmax, 0);
        out.ry = norm_axis_w(ji->dwRpos, c->wRmin, c->wRmax, 1);
        SHORT z = norm_axis_w(ji->dwZpos, c->wZmin, c->wZmax, 0);
        if (z > 512) out.lt = (BYTE)((int)z * 255 / 32767);
        if (z < -512) out.rt = (BYTE)((int)(-z) * 255 / 32767);
    } else if (hasZ && hasU && hasV && !hasR) {
        /* 5-axis Wine HID variant: V=Rx, U=Ry, Z=shared triggers (matches iw-pad-waw-input.hpp). */
        out.rx = norm_axis_w(ji->dwVpos, c->wVmin, c->wVmax, 0);
        out.ry = norm_axis_w(ji->dwUpos, c->wUmin, c->wUmax, 1);
        SHORT z = norm_axis_w(ji->dwZpos, c->wZmin, c->wZmax, 0);
        if (z > 512) out.lt = (BYTE)((int)z * 255 / 32767);
        if (z < -512) out.rt = (BYTE)((int)(-z) * 255 / 32767);
    } else if (hasZ && hasR && hasU && hasV && use_base && b->six_mode == SIX_XINPUT) {
        out.rx = norm_axis_w(ji->dwVpos, c->wVmin, c->wVmax, 0);
        out.ry = norm_axis_w(ji->dwUpos, c->wUmin, c->wUmax, 1);
        out.lt = norm_trig_base(ji->dwZpos, c->wZmin, c->wZmax, b->z0, 1);
        out.rt = norm_trig_base(ji->dwRpos, c->wRmin, c->wRmax, b->r0, 1);
    } else if (hasZ && hasR && hasU && hasV && use_base && b->six_mode == SIX_SDL) {
        out.rx = norm_axis_w(ji->dwZpos, c->wZmin, c->wZmax, 0);
        out.ry = norm_axis_w(ji->dwVpos, c->wVmin, c->wVmax, 1);
        out.lt = norm_trig_base(ji->dwUpos, c->wUmin, c->wUmax, b->u0, 1);
        out.rt = norm_trig_base(ji->dwRpos, c->wRmin, c->wRmax, b->r0, 1);
    } else {
        if (hasZ && hasR) {
            out.rx = norm_axis_w(ji->dwZpos, c->wZmin, c->wZmax, 0);
            out.ry = norm_axis_w(ji->dwRpos, c->wRmin, c->wRmax, 1);
        } else if (hasU && hasR) {
            out.rx = norm_axis_w(ji->dwUpos, c->wUmin, c->wUmax, 0);
            out.ry = norm_axis_w(ji->dwRpos, c->wRmin, c->wRmax, 1);
        } else if (hasZ && hasU) {
            out.rx = norm_axis_w(ji->dwZpos, c->wZmin, c->wZmax, 0);
            out.ry = norm_axis_w(ji->dwUpos, c->wUmin, c->wUmax, 1);
        }
        if (hasU && hasV) {
            out.lt = norm_trig_base(ji->dwVpos, c->wVmin, c->wVmax, use_base ? b->v0 : 0, use_base);
            out.rt = norm_trig_base(ji->dwUpos, c->wUmin, c->wUmax, use_base ? b->u0 : 0, use_base);
        }
    }

    DWORD raw = ji->dwButtons;
    if (fam == FAM_DS3) {
        static const WORD kDs3[16] = {
            B_BACK, B_L3, B_R3, B_START, B_UP, B_RIGHT, B_DOWN, B_LEFT,
            0, 0, B_LB, B_RB, B_Y, B_B, B_A, B_X
        };
        for (int i = 0; i < 16; i++) if (kDs3[i] && (raw & (1u << i))) out.buttons |= kDs3[i];
        if (out.lt < 16 && (raw & (1u << 8))) out.lt = 255;
        if (out.rt < 16 && (raw & (1u << 9))) out.rt = 255;
    } else if (fam == FAM_SONY || fam == FAM_LOGITECH) {
        static const WORD kSony[12] = { B_X, B_A, B_B, B_Y, B_LB, B_RB, 0, 0, B_BACK, B_START, B_L3, B_R3 };
        for (int i = 0; i < 12; i++) if (kSony[i] && (raw & (1u << i))) out.buttons |= kSony[i];
        if (fam == FAM_SONY && (raw & (1u << 13))) out.buttons |= B_BACK;
        if (out.lt < 16 && (raw & (1u << 6))) out.lt = 255;
        if (out.rt < 16 && (raw & (1u << 7))) out.rt = 255;
    } else if (fam == FAM_NINTENDO) {
        static const WORD kNin[12] = { B_A, B_B, B_X, B_Y, B_LB, B_RB, 0, 0, B_BACK, B_START, B_L3, B_R3 };
        for (int i = 0; i < 12; i++) if (kNin[i] && (raw & (1u << i))) out.buttons |= kNin[i];
        if (out.lt < 16 && (raw & (1u << 6))) out.lt = 255;
        if (out.rt < 16 && (raw & (1u << 7))) out.rt = 255;
    } else if (is_xinput_winmm_caps(c)) {
        static const WORD kXbox[10] = { B_A, B_B, B_X, B_Y, B_LB, B_RB, B_BACK, B_START, B_L3, B_R3 };
        for (int i = 0; i < 10; i++) if (raw & (1u << i)) out.buttons |= kXbox[i];
    } else if (c->wNumButtons >= 12) {
        static const WORD kGen12[12] = { B_A, B_B, B_X, B_Y, B_LB, B_RB, 0, 0, B_BACK, B_START, B_L3, B_R3 };
        for (int i = 0; i < 12; i++) if (kGen12[i] && (raw & (1u << i))) out.buttons |= kGen12[i];
        if (out.lt < 16 && (raw & (1u << 6))) out.lt = 255;
        if (out.rt < 16 && (raw & (1u << 7))) out.rt = 255;
    } else {
        static const WORD kXbox[10] = { B_A, B_B, B_X, B_Y, B_LB, B_RB, B_BACK, B_START, B_L3, B_R3 };
        for (int i = 0; i < 10; i++) if (raw & (1u << i)) out.buttons |= kXbox[i];
    }

    DWORD pov = ji->dwPOV;
    if (pov != 0xFFFFu && pov <= 36000u) {
        if (pov >= 31500u || pov <= 4500u) out.buttons |= B_UP;
        if (pov >= 4500u && pov <= 13500u) out.buttons |= B_RIGHT;
        if (pov >= 13500u && pov <= 22500u) out.buttons |= B_DOWN;
        if (pov >= 22500u && pov <= 31500u) out.buttons |= B_LEFT;
    }
    return out;
}

typedef struct {
    int joy;
    DWORD next_scan;
    DWORD next_caps;
    JOYCAPSW caps;
    WinmmBase base[16];
    PAD alt_base[16];
    int alt_has_base[16];
    PAD prev_out;
    DWORD packet;
} WinmmSel;

static int winmm_caps_changed(const JOYCAPSW *a, const JOYCAPSW *b)
{
    return a->wMid != b->wMid || a->wPid != b->wPid || a->wNumAxes != b->wNumAxes ||
           a->wNumButtons != b->wNumButtons || a->wCaps != b->wCaps ||
           wcsncmp(a->szPname, b->szPname, MAXPNAMELEN) != 0;
}

static int winmm_sel_poll(WinmmSel *w, DWORD now, PADSTATE *out)
{
    memset(out, 0, sizeof *out);
    if (!p_joyGetNumDevs || !p_joyGetDevCapsW || !p_joyGetPosEx) return 0;
    JOYINFOEX ji;
    memset(&ji, 0, sizeof ji);
    ji.dwSize = sizeof ji;
    ji.dwFlags = JOY_RETURNALL | JOY_RETURNPOVCTS;
    if (w->joy >= 0 && w->joy < 16 && p_joyGetPosEx((UINT)w->joy, &ji) == JOYERR_NOERROR) {
        if ((LONG)(now - w->next_caps) >= 0) {
            w->next_caps = now + 2000;
            JOYCAPSW fresh;
            if (p_joyGetDevCapsW((UINT)w->joy, &fresh, sizeof fresh) == JOYERR_NOERROR &&
                winmm_caps_changed(&fresh, &w->caps)) {
                w->caps = fresh;
                memset(&w->base[w->joy], 0, sizeof w->base[w->joy]);
                w->alt_has_base[w->joy] = 0;
            }
        }
        PAD p = translate_winmm_pad(&w->caps, &ji, &w->base[w->joy]);
        if (!w->alt_has_base[w->joy]) { w->alt_base[w->joy] = p; w->alt_has_base[w->joy] = 1; }
        if (!pad_active_from_base(&p, &w->alt_base[w->joy], 6500) && (LONG)(now - w->next_scan) >= 0) {
            w->next_scan = now + 250;
            UINT n = p_joyGetNumDevs();
            for (UINT i = 0; i < n && i < 16; i++) {
                if ((int)i == w->joy) continue;
                JOYCAPSW caps;
                JOYINFOEX altJi;
                memset(&altJi, 0, sizeof altJi);
                altJi.dwSize = sizeof altJi;
                altJi.dwFlags = JOY_RETURNALL | JOY_RETURNPOVCTS;
                if (p_joyGetDevCapsW(i, &caps, sizeof caps) != JOYERR_NOERROR || caps.wNumAxes < 4 ||
                    p_joyGetPosEx(i, &altJi) != JOYERR_NOERROR) {
                    memset(&w->base[i], 0, sizeof w->base[i]);
                    w->alt_has_base[i] = 0;
                    continue;
                }
                PAD snap = translate_winmm_pad(&caps, &altJi, &w->base[i]);
                int act = pad_delta_activity(&snap, &w->alt_base[i], w->alt_has_base[i]);
                if (!w->alt_has_base[i]) { w->alt_base[i] = snap; w->alt_has_base[i] = 1; }
                if (act) {
                    w->joy = (int)i;
                    w->caps = caps;
                    w->next_caps = now + 2000;
                    p = snap;
                    break;
                }
            }
        }
        if (memcmp(&p, &w->prev_out, sizeof p) != 0) { w->prev_out = p; w->packet++; }
        out->pad = p;
        out->packet = w->packet;
        return 1;
    }
    int immediate = w->joy >= 0;
    if (w->joy >= 0 && w->joy < 16) {
        memset(&w->base[w->joy], 0, sizeof w->base[w->joy]);
        w->alt_has_base[w->joy] = 0;
    }
    w->joy = -1;
    if (!immediate && (LONG)(now - w->next_scan) < 0) return 0;
    w->next_scan = now + 250;
    UINT n = p_joyGetNumDevs();
    int first = -1;
    JOYCAPSW first_caps;
    PAD first_pad;
    memset(&first_caps, 0, sizeof first_caps);
    memset(&first_pad, 0, sizeof first_pad);
    for (UINT i = 0; i < n && i < 16; i++) {
        JOYCAPSW caps;
        JOYINFOEX candJi;
        memset(&candJi, 0, sizeof candJi);
        candJi.dwSize = sizeof candJi;
        candJi.dwFlags = JOY_RETURNALL | JOY_RETURNPOVCTS;
        if (p_joyGetDevCapsW(i, &caps, sizeof caps) != JOYERR_NOERROR || caps.wNumAxes < 4 ||
            p_joyGetPosEx(i, &candJi) != JOYERR_NOERROR) {
            memset(&w->base[i], 0, sizeof w->base[i]);
            w->alt_has_base[i] = 0;
            continue;
        }
        PAD snap = translate_winmm_pad(&caps, &candJi, &w->base[i]);
        if (first < 0) { first = (int)i; first_caps = caps; first_pad = snap; }
        int act = pad_delta_activity(&snap, &w->alt_base[i], w->alt_has_base[i]);
        if (!w->alt_has_base[i]) { w->alt_base[i] = snap; w->alt_has_base[i] = 1; }
        if (act) {
            w->joy = (int)i;
            w->caps = caps;
            w->next_caps = now + 2000;
            w->prev_out = snap;
            w->packet++;
            out->pad = snap;
            out->packet = w->packet;
            return 1;
        }
    }
    if (first < 0) return 0;
    w->joy = first;
    w->caps = first_caps;
    w->next_caps = now + 2000;
    w->prev_out = first_pad;
    w->packet++;
    out->pad = first_pad;
    out->packet = w->packet;
    return 1;
}

typedef struct {
    int prefer_winmm;
    int winmm_base_valid;
    WORD last_w_btn;
    BYTE last_w_lt, last_w_rt;
    int w_lt_armed, w_rt_armed;
    SHORT base_w_lx, base_w_ly, base_w_rx, base_w_ry;
    int x_base_valid;
    PAD x_base;
    DWORD next_probe;
} PadArb;

static void arb_record_w(PadArb *a, const PAD *w)
{
    a->last_w_btn = w->buttons; a->last_w_lt = w->lt; a->last_w_rt = w->rt;
    a->w_lt_armed = (w->lt <= 64); a->w_rt_armed = (w->rt <= 64);
    a->base_w_lx = w->lx; a->base_w_ly = w->ly; a->base_w_rx = w->rx; a->base_w_ry = w->ry;
    a->winmm_base_valid = 1;
}

static void arb_clear_w(PadArb *a)
{
    a->last_w_btn = 0; a->last_w_lt = 0; a->last_w_rt = 0;
    a->w_lt_armed = 0; a->w_rt_armed = 0;
    a->base_w_lx = a->base_w_ly = a->base_w_rx = a->base_w_ry = 0;
    a->winmm_base_valid = 0;
}

static int dual_pad_poll(PadArb *a, XInputSel *xsel, GETSTATE get, WinmmSel *wsel, DWORD now, PADSTATE *out)
{
    memset(out, 0, sizeof *out);
    PADSTATE xst;
    int has_x = xinput_sel_poll(xsel, get, now, &xst);
    if (!has_x) {
        a->x_base_valid = 0;
    } else if (!a->x_base_valid) {
        a->x_base = xst.pad;
        a->x_base_valid = 1;
    }
    int x_real = has_x && pad_active_from_base(&xst.pad, &a->x_base, 8000);
    if (a->prefer_winmm) {
        int x_fresh = has_x &&
                      (((xst.pad.buttons & ~a->x_base.buttons) != 0) ||
                       (a->x_base.buttons == 0 && xst.pad.buttons != 0) ||
                       (xst.pad.lt > 64 && abs((int)xst.pad.lt - (int)a->x_base.lt) > 36) ||
                       (xst.pad.rt > 64 && abs((int)xst.pad.rt - (int)a->x_base.rt) > 36) ||
                       pad_stick_delta(&xst.pad, &a->x_base, 9000));
        if (x_fresh) {
            a->prefer_winmm = 0;
            *out = xst;
            return 1;
        }
        PADSTATE wst;
        if (winmm_sel_poll(wsel, now, &wst)) {
            a->last_w_btn = wst.pad.buttons; a->last_w_lt = wst.pad.lt; a->last_w_rt = wst.pad.rt;
            a->winmm_base_valid = 1;
            *out = wst;
            return 1;
        }
        a->prefer_winmm = 0;
        arb_clear_w(a);
    } else if (x_real) {
        *out = xst;
        return 1;
    }
    if (!has_x) {
        PADSTATE wst;
        if (winmm_sel_poll(wsel, now, &wst)) {
            if (!a->winmm_base_valid) arb_record_w(a, &wst.pad);
            else { a->last_w_btn = wst.pad.buttons; a->last_w_lt = wst.pad.lt; a->last_w_rt = wst.pad.rt; }
            *out = wst;
            return 1;
        }
        arb_clear_w(a);
        return 0;
    }
    if ((LONG)(now - a->next_probe) >= 0) {
        a->next_probe = now + 32;
        PADSTATE wst;
        if (winmm_sel_poll(wsel, now, &wst)) {
            if (!a->winmm_base_valid) {
                arb_record_w(a, &wst.pad);
            } else {
                if (wst.pad.lt <= 64) a->w_lt_armed = 1;
                if (wst.pad.rt <= 64) a->w_rt_armed = 1;
                WORD newly_btn = (WORD)(wst.pad.buttons & ~a->last_w_btn);
                int newly_lt = (a->w_lt_armed && wst.pad.lt > 100);
                int newly_rt = (a->w_rt_armed && wst.pad.rt > 100);
                if (newly_lt) a->w_lt_armed = 0;
                if (newly_rt) a->w_rt_armed = 0;
                int newly_trig = newly_lt || newly_rt;
                int moved_stick = abs((int)wst.pad.lx - (int)a->base_w_lx) > 11000 ||
                                  abs((int)wst.pad.ly - (int)a->base_w_ly) > 11000 ||
                                  abs((int)wst.pad.rx - (int)a->base_w_rx) > 11000 ||
                                  abs((int)wst.pad.ry - (int)a->base_w_ry) > 11000;
                a->last_w_btn = wst.pad.buttons; a->last_w_lt = wst.pad.lt; a->last_w_rt = wst.pad.rt;
                if (newly_btn || newly_trig || moved_stick) {
                    a->prefer_winmm = 1;
                    *out = wst;
                    return 1;
                }
            }
        } else {
            arb_clear_w(a);
        }
    }
    *out = xst;
    return 1;
}

int WINAPI WinMain(HINSTANCE instance, HINSTANCE previous, LPSTR command_line, int show)
{
    (void)instance; (void)previous; (void)show;
    GETSTATE get = NULL;
    static const char *const kXInputDlls[] = { "xinput1_4.dll", "xinput1_3.dll", "xinput9_1_0.dll" };
    for (int i = 0; i < 3 && !get; i++) {
        HMODULE x = LoadLibraryA(kXInputDlls[i]);
        if (x) get = (GETSTATE)GetProcAddress(x, "XInputGetState");
    }
    int has_winmm = load_system_winmm();
    if (!get && !has_winmm) return 1;
    int seconds = atoi(command_line);
    int keys = strstr(command_line, "keys") != NULL;
    int q3 = keys && strstr(command_line, "q3") != NULL;
    const char *cod1_mp = q3 ? strstr(command_line, "cod1-mp") : NULL;
    Cod1MPProfile profile = {0};
    Cod1MPStick *stick = NULL;
    HANDLE owner = NULL;
    DWORD started = GetTickCount();
    int reported = 0;
    if (cod1_mp) {
        profile = cod1_mp_profile(cod1_mp + strlen("cod1-mp"));
        char name[96];
        DWORD length = GetEnvironmentVariableA("SIL_COD1_MP_STICK", name, sizeof(name));
        if (length && length < sizeof(name)) {
            stick = cod1_mp_map(name, &profile, &owner);
            if (!stick) fprintf(stderr, "Siliconium: CoD1 MP stick sharing unavailable, using mouse events.\n");
        }
    }
    int ads_key = keys || strstr(command_line, "ads-key") != NULL;
    int ads_toggle = !ads_key && strstr(command_line, "ads-toggle") != NULL;
    if (seconds <= 0) seconds = 21600;
    const DWORD end = GetTickCount() + (DWORD)seconds * 1000;
    timeBeginPeriod(1);

    int w = 0, a = 0, s = 0, d = 0, jump = 0, crouch = 0, prone = 0, reload = 0, sprint = 0, melee = 0;
    int use = 0, frag = 0, special = 0, esc = 0, tab = 0, up = 0, left = 0, right = 0, down = 0, fire = 0, ads = 0, next = 0;
    DWORD b_down_at = 0, edge_since = 0, still_since = GetTickCount();
    int last_rx = 0, last_ry = 0, rest_x = 0, rest_y = 0;
    int connected = 0;
    DWORD connected_at = 0;
    double fx = 0, fy = 0, vx = 0, vy = 0;
    /* CoD1 MP samples more often to keep up with high refresh rates.
       Preserve the previous polling and look response for all other games. */
    const int tick = cod1_mp ? 4 : 8;
    const int idle_tick = cod1_mp ? 8 : 33;
    Cod1MPLook look = {0};
    LARGE_INTEGER frequency = {0}, last = {0};
    if (cod1_mp) QueryPerformanceFrequency(&frequency);
    DWORD now0 = GetTickCount();
    DWORD last_packet = 0, idle_since = now0;
    XInputSel xsel;
    memset(&xsel, 0, sizeof xsel);
    xsel.slot = -1;
    xsel.next_scan = now0;
    WinmmSel wsel;
    memset(&wsel, 0, sizeof wsel);
    wsel.joy = -1;
    wsel.next_scan = now0;
    PadArb arb;
    memset(&arb, 0, sizeof arb);

    while ((LONG)(end - GetTickCount()) > 0) {
        PADSTATE st;
        int got_pad = dual_pad_poll(&arb, &xsel, get, &wsel, GetTickCount(), &st);
        if (!got_pad) {   /* no controller: let go of everything */
            memset(&st, 0, sizeof st);
            if (stick) cod1_mp_publish(stick, 0, 0, 0);
            Sleep(250);
        }
        /* a controller that has just connected reports stale sticks for a
           moment (a jolt of the view): ignore it for half a second */
        if (got_pad && !connected) { connected = 1; connected_at = GetTickCount(); }
        if (!got_pad) {
            connected = 0;
            if (cod1_mp) {
                rest_x = rest_y = 0;
                look = (Cod1MPLook){0};
                last.QuadPart = 0;
            }
        }
        if (connected && GetTickCount() - connected_at < 500) { memset(&st.pad, 0, sizeof st.pad); still_since = GetTickCount(); }
        PAD p = st.pad;
        WORD bt = p.buttons;

        /* movement: the left stick as W A S D (a quarter of the way) */
        double lx = axis(p.lx, 0.24), ly = axis(p.ly, 0.24);
        /* with a margin: a stick resting on the threshold would press and
           release the key many times a second */
        hold(&w, ly > (w ? 0.18 : 0.28), SC_W); hold(&s, ly < -(s ? 0.18 : 0.28), SC_S);
        hold(&a, lx < -(a ? 0.18 : 0.28), SC_A); hold(&d, lx > (d ? 0.18 : 0.28), SC_D);
        releases_due(&w, &a, &s, &d);

        /* aim: the right stick as mouse movement, curved for precision */
        int aiming;
        if (stick) cod1_mp_publish(stick, p.rx, p.ry, p.lt > 63);
        /* Never feed the same movement through both paths. If this launch
           cannot use WineMetalGL, retain controller support via SendInput. */
        if (stick && (stick->reading || GetTickCount() - started < 10000)) {
            aiming = hypot(p.rx, p.ry) > profile.deadzone * 32767.0;
            if (stick->reading && reported != 1) {
                fprintf(stderr, "Siliconium: CoD1 MP reading right stick per frame. Mouse events off.\n");
                reported = 1;
            }
        } else if (cod1_mp) {
            if (stick && !reported) {
                fprintf(stderr, "Siliconium: CoD1 MP waiting for game input, using mouse events.\n");
                reported = 2;
            }
            LARGE_INTEGER now = {0};
            double dt = tick * 0.001;
            if (frequency.QuadPart > 0 && QueryPerformanceCounter(&now) && last.QuadPart)
                dt = (double)(now.QuadPart - last.QuadPart) / frequency.QuadPart;
            last = now;
            int dx, dy;
            cod1_mp_look(&look, &profile, p.rx / 32767.0, p.ry / 32767.0, p.lt > 63, dt, &dx, &dy);
            aiming = look.moving;
            if (dx || dy) mouse(MOUSEEVENTF_MOVE, dx, dy, 0);
        } else {
            /* drift: a stick resting off centre (worn sticks) would turn the view
               by itself. When it has stayed still, a little off centre, for 3 s,
               that point becomes its centre; then a radial dead zone. */
            DWORD tnow = GetTickCount();
            if (abs(p.rx - last_rx) > 700 || abs(p.ry - last_ry) > 700) { last_rx = p.rx; last_ry = p.ry; still_since = tnow; }
            double rawx = (p.rx - rest_x) / 32767.0, rawy = (p.ry - rest_y) / 32767.0;
            if (tnow - still_since > 3000 && sqrt((p.rx / 32767.0) * (p.rx / 32767.0) + (p.ry / 32767.0) * (p.ry / 32767.0)) < 0.15) {
                rest_x = p.rx; rest_y = p.ry; rawx = rawy = 0;
            }
            double rmag = sqrt(rawx * rawx + rawy * rawy), rx = 0, ry = 0;
            if (rmag > 0.16) {
                double scaled = fmin(1.0, (rmag - 0.16) / (1 - 0.16));
                rx = rawx / rmag * scaled; ry = rawy / rmag * scaled;
            }
            double cx = rx * fabs(rx), cy = ry * fabs(ry);
            /* acceleration as on the consoles: the aim speed builds up to the
               stick's instead of jumping to it (about 0.15 s), slows down at once,
               and held at full tilt the turn speeds up by half over 0.4 s */
            DWORD now = GetTickCount();
            double mag = sqrt(rx * rx + ry * ry);
            if (mag > 0.93) { if (!edge_since) edge_since = now; } else edge_since = 0;
            double boost = edge_since ? 1.0 + 0.5 * fmin(1.0, (now - edge_since) / 400.0) : 1.0;
            double tx = cx * boost, ty = cy * boost;
            vx += (fabs(tx) > fabs(vx) && tx * vx >= 0) ? (tx - vx) * 0.12 : (tx - vx) * 0.6;
            vy += (fabs(ty) > fabs(vy) && ty * vy >= 0) ? (ty - vy) * 0.12 : (ty - vy) * 0.6;
            if (!rx && fabs(vx) < 0.01) vx = 0;
            if (!ry && fabs(vy) < 0.01) vy = 0;
            fx += vx * 22.0;          /* counts per 8 ms tick at full tilt (~260 degrees/s at sensitivity 5) */
            fy += -vy * 11.0;         /* up/down slower, as on the consoles */
            LONG mx = (LONG)fx, my = (LONG)fy;
            if (mx || my) { mouse(MOUSEEVENTF_MOVE, mx, my, 0); fx -= mx; fy -= my; }
            aiming = rx || ry;
        }

        int rt = p.rt > 40, lt = p.lt > (cod1_mp ? 63 : 40);
        if (rt != fire) { mouse(rt ? MOUSEEVENTF_LEFTDOWN : MOUSEEVENTF_LEFTUP, 0, 0, 0); fire = rt; }
        if (lt != ads) {
            if (ads_key) { key(SC_KP0, lt); if (!lt) release_again(SC_KP0); }
            else if (ads_toggle) { mouse(MOUSEEVENTF_RIGHTDOWN, 0, 0, 0); Sleep(20); mouse(MOUSEEVENTF_RIGHTUP, 0, 0, 0); }
            else mouse(lt ? MOUSEEVENTF_RIGHTDOWN : MOUSEEVENTF_RIGHTUP, 0, 0, 0);
            ads = lt;
        }

        /* B: crouch on a tap, prone when held */
        int bnow = !!(bt & B_B);
        WORD sc_crouch = keys ? SC_KP1 : SC_C, sc_prone = keys ? SC_KP2 : SC_CTRL;
        if (bnow && !b_down_at) b_down_at = GetTickCount();
        if (bnow && b_down_at && !prone && GetTickCount() - b_down_at > 350) { key(sc_prone, 1); Sleep(15); key(sc_prone, 0); prone = 1; }
        if (!bnow && b_down_at) {
            if (!prone) { key(sc_crouch, 1); Sleep(15); key(sc_crouch, 0); }
            b_down_at = 0; prone = 0;
        }
        (void)crouch;
        int xnow = !!(bt & B_X), ynow = !!(bt & B_Y), unow = !!(bt & B_UP);
        hold(&esc, !!(bt & B_START), SC_ESC);
        hold(&tab, !!(bt & B_BACK), SC_TAB);
        if (keys) {
            hold(&jump, !!(bt & B_A), SC_KP5);
            hold(&reload, xnow, SC_KP3);
            if (q3) hold(&use, xnow, SC_F11);
            hold(&next, ynow, SC_KP4);
            hold(&sprint, !!(bt & B_L3), SC_KP8);
            hold(&melee, !!(bt & B_R3), SC_KP9);
            hold(&frag, !!(bt & B_RB), SC_KP7);
            hold(&special, !!(bt & B_LB), SC_KP6);
            hold(&up, unow, SC_KPDEL);
            hold(&down, !!(bt & B_DOWN), SC_KPMINUS);
            hold(&left, !!(bt & B_LEFT), SC_KPPLUS);
            hold(&right, !!(bt & B_RIGHT), SC_KPSTAR);
        } else {
            hold(&jump, !!(bt & B_A), SC_SPACE);
            if (xnow != reload) { key(SC_R, xnow); key(SC_F, xnow); reload = xnow; }
            if (ynow && !next) mouse(MOUSEEVENTF_WHEEL, 0, 0, (DWORD)-WHEEL_DELTA);
            next = ynow;
            hold(&sprint, !!(bt & B_L3), SC_SHIFT);
            hold(&melee, !!(bt & B_R3), SC_V);
            hold(&frag, !!(bt & B_RB), SC_G);
            hold(&special, !!(bt & B_LB), SC_4);
            if (unow != up) { key(SC_N, unow); key(SC_1, unow); up = unow; }
            hold(&left, !!(bt & B_LEFT), SC_3);
            hold(&right, !!(bt & B_RIGHT), SC_5);
            hold(&down, !!(bt & B_DOWN), SC_2);
        }

        if (got_pad) {
            int busy = bt || p.lt > 40 || p.rt > 40 || lx || ly || aiming || st.packet != last_packet;
            last_packet = st.packet;
            if (busy) idle_since = GetTickCount();
            Sleep(GetTickCount() - idle_since > 500 ? idle_tick : tick);
        }
    }
    if (stick) {
        cod1_mp_publish(stick, 0, 0, 0);
        UnmapViewOfFile(stick);
        CloseHandle(owner);
    }
    timeEndPeriod(1);
    return 0;
}
