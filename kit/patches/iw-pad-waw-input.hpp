// SPDX-License-Identifier: GPL-3.0-only
// Universal controller polling, WinMM translation, and WaW stick/menu helpers.
// Kept free of Windows API calls so offline unit tests can exercise every path.
#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cwctype>

namespace waw_input {

// XInput bitmasks (match xinput.h without pulling windows.h into host tests).
constexpr uint16_t kDpadUp = 0x0001;
constexpr uint16_t kDpadDown = 0x0002;
constexpr uint16_t kDpadLeft = 0x0004;
constexpr uint16_t kDpadRight = 0x0008;
constexpr uint16_t kStart = 0x0010;
constexpr uint16_t kBack = 0x0020;
constexpr uint16_t kLThumb = 0x0040;
constexpr uint16_t kRThumb = 0x0080;
constexpr uint16_t kLShoulder = 0x0100;
constexpr uint16_t kRShoulder = 0x0200;
constexpr uint16_t kBtnA = 0x1000;
constexpr uint16_t kBtnB = 0x2000;
constexpr uint16_t kBtnX = 0x4000;
constexpr uint16_t kBtnY = 0x8000;

constexpr uint32_t kCapHasZ = 0x0001;
constexpr uint32_t kCapHasR = 0x0002;
constexpr uint32_t kCapHasU = 0x0004;
constexpr uint32_t kCapHasV = 0x0008;
constexpr uint32_t kPovCentered = 0xFFFFu;

struct PadSnapshot {
  uint16_t buttons = 0;
  uint8_t lt = 0, rt = 0;
  int16_t lx = 0, ly = 0, rx = 0, ry = 0;
};

inline bool has_activity(const PadSnapshot& s) {
  auto moved = [](int16_t v) { return v > 7000 || v < -7000; };
  return s.buttons != 0 || s.lt > 25 || s.rt > 25 ||
         moved(s.lx) || moved(s.ly) || moved(s.rx) || moved(s.ry);
}

// Tracks all four XInput slots so controllers on slots 1-3, hot-plugged pads,
// and setups with an idle/virtual device on slot 0 all work without restarting.
struct XInputSelector {
  int slot = -1;
  uint32_t nextScan = 0;
  bool everLogged = false;

  template <class PollFn, class LogFn>
  bool poll(uint32_t now, PollFn&& pollSlot, LogFn&& log, PadSnapshot& out) {
    out = {};
    bool connected = false;
    if (slot >= 0 && pollSlot(slot, out)) {
      connected = true;
      if (has_activity(out)) return true;
      if (int32_t(now - nextScan) < 0) return true;
      nextScan = now + 500;
      for (int i = 0; i < 4; ++i) {
        if (i == slot) continue;
        PadSnapshot alt{};
        if (pollSlot(i, alt) && has_activity(alt)) {
          slot = i;
          out = alt;
          log("switched to XInput pad in slot %d", i);
          return true;
        }
      }
      return true;
    }

    // Active slot disconnected: check other slots right away before waiting.
    bool immediate = slot >= 0;
    slot = -1;
    if (!immediate && int32_t(now - nextScan) < 0) return false;
    nextScan = now + 250;
    int first = -1;
    PadSnapshot firstSnap{};
    for (int i = 0; i < 4; ++i) {
      PadSnapshot cand{};
      if (!pollSlot(i, cand)) continue;
      if (first < 0) { first = i; firstSnap = cand; }
      if (has_activity(cand)) {
        slot = i;
        out = cand;
        log("pad in slot %d", i);
        return true;
      }
    }
    if (first >= 0) {
      slot = first;
      out = firstSnap;
      log("pad in slot %d", first);
      connected = true;
    }
    return connected;
  }
};

// Arbitrates between XInput (preferred, slots 0-3) and WinMM fallback so a
// WinMM-only pad works even if an idle/virtual XInput slot is present, while
// static off-center axes on flight sticks/pedals cannot hijack XInput.
struct DualPadArbitrator {
  bool preferWinmm = false;
  bool winmmBaselineValid = false;
  uint16_t lastWinmmButtons = 0;
  uint8_t lastWinmmLt = 0, lastWinmmRt = 0;
  uint32_t nextProbe = 0;

  template <class PollXInput, class PollWinmm>
  bool poll(uint32_t now, PollXInput&& pollXInput, PollWinmm&& pollWinmm, PadSnapshot& out) {
    out = {};
    PadSnapshot xSnap{};
    const bool hasX = pollXInput(xSnap);
    if (hasX && has_activity(xSnap)) {
      preferWinmm = false;
      out = xSnap;
      return true;
    }
    if (preferWinmm) {
      PadSnapshot wSnap{};
      if (pollWinmm(wSnap)) {
        lastWinmmButtons = wSnap.buttons;
        lastWinmmLt = wSnap.lt;
        lastWinmmRt = wSnap.rt;
        winmmBaselineValid = true;
        out = wSnap;
        return true;
      }
      preferWinmm = false;
    }
    if (!hasX) {
      PadSnapshot wSnap{};
      if (pollWinmm(wSnap)) {
        lastWinmmButtons = wSnap.buttons;
        lastWinmmLt = wSnap.lt;
        lastWinmmRt = wSnap.rt;
        winmmBaselineValid = true;
        out = wSnap;
        return true;
      }
      lastWinmmButtons = 0;
      lastWinmmLt = 0;
      lastWinmmRt = 0;
      winmmBaselineValid = false;
      return false;
    }
    if (int32_t(now - nextProbe) >= 0) {
      nextProbe = now + 250;
      PadSnapshot wSnap{};
      if (pollWinmm(wSnap)) {
        const uint16_t newlyPressed = uint16_t(wSnap.buttons & ~lastWinmmButtons);
        const bool newlyTrigger = winmmBaselineValid &&
                                  ((wSnap.lt > 128 && lastWinmmLt <= 128) ||
                                   (wSnap.rt > 128 && lastWinmmRt <= 128));
        lastWinmmButtons = wSnap.buttons;
        lastWinmmLt = wSnap.lt;
        lastWinmmRt = wSnap.rt;
        winmmBaselineValid = true;
        if (newlyPressed != 0 || newlyTrigger) {
          preferWinmm = true;
          out = wSnap;
          return true;
        }
      } else {
        lastWinmmButtons = 0;
        lastWinmmLt = 0;
        lastWinmmRt = 0;
        winmmBaselineValid = false;
      }
    }
    out = xSnap;
    return true;
  }
};

enum class WinmmFamily { xboxGeneric, sony, nintendo, logitechDirect };

struct WinmmCaps {
  uint16_t vendor = 0, product = 0;
  uint32_t caps = 0;
  uint32_t numAxes = 0, numButtons = 0;
  uint32_t xMin = 0, xMax = 65535;
  uint32_t yMin = 0, yMax = 65535;
  uint32_t zMin = 0, zMax = 65535;
  uint32_t rMin = 0, rMax = 65535;
  uint32_t uMin = 0, uMax = 65535;
  uint32_t vMin = 0, vMax = 65535;
  const wchar_t* name = L"";
};

struct WinmmRaw {
  uint32_t x = 32768, y = 32768, z = 32768, r = 32768, u = 0, v = 0;
  uint32_t buttons = 0;
  uint32_t pov = kPovCentered;
};

inline bool wcontains_ci(const wchar_t* hay, const wchar_t* needle) {
  if (!hay || !needle || !*needle) return false;
  for (const wchar_t* h = hay; *h; ++h) {
    const wchar_t *a = h, *b = needle;
    while (*a && *b && std::towlower(*a) == std::towlower(*b)) { ++a; ++b; }
    if (!*b) return true;
  }
  return false;
}

// Wine exposes XInput-mapped controllers (including DS4/DualSense/Switch via
// WineBus SDL) through WinMM with their original USB VID/PID but the standard
// 5-axis, 10-button XInput layout (X/Y LS, U/R RS, shared Z triggers, no V).
inline bool is_xinput_winmm_layout(const WinmmCaps& c) {
  const bool hasZ = (c.caps & kCapHasZ) != 0;
  const bool hasR = (c.caps & kCapHasR) != 0;
  const bool hasU = (c.caps & kCapHasU) != 0;
  const bool hasV = (c.caps & kCapHasV) != 0;
  return hasZ && hasR && hasU && !hasV && c.numAxes <= 5 && c.numButtons <= 10;
}

// Licensed and third-party wired PS4 controllers (Hori, Nacon, Razer Raiju,
// PowerA, PDP/Victrix, Qanba, Astro, Scuf, Mad Catz, Brook/Zeroplus/generic
// USB PS4 clones) use the exact 6-axis, 13-14 button DS4 HID layout even when
// Wine's WinMM driver reports szPname as "Wine joystick driver".
inline bool is_ps4_hid_vendor(const WinmmCaps& c) {
  switch (c.vendor) {
    case 0x054Cu:  // Sony
    case 0x0738u:  // Mad Catz PS4
    case 0x0C12u:  // Zeroplus / Brook / PS4 USB clones
    case 0x0E6Fu:  // PDP / Victrix PS4
    case 0x0F0Du:  // Hori PS4
    case 0x11C0u:  // Snakebyte / Betop PS4
    case 0x146Bu:  // Nacon / Bigben PS4
    case 0x20D6u:  // PowerA PS4
    case 0x2563u:  // ShenZhen ShanWan PS4 clones
    case 0x2C22u:  // Qanba PS4
    case 0x2E95u:  // Scuf PS4
    case 0x7545u:  // Generic PS4 USB clones
    case 0x9886u:  // Astro C40 PS4
      return true;
    case 0x1532u:  // Razer Raiju / Panthera PS4
      return c.product == 0x0401u || (c.product >= 0x1000u && c.product <= 0x100Fu);
    default:
      return false;
  }
}

inline WinmmFamily classify_winmm(const WinmmCaps& c) {
  if (is_xinput_winmm_layout(c)) {
    return WinmmFamily::xboxGeneric;
  }
  const bool sixAxisDs4Shape = (c.caps & (kCapHasZ | kCapHasR | kCapHasU | kCapHasV)) ==
                                   (kCapHasZ | kCapHasR | kCapHasU | kCapHasV) &&
                               c.numButtons >= 13;
  if (c.vendor == 0x054Cu || (sixAxisDs4Shape && is_ps4_hid_vendor(c)) ||
      wcontains_ci(c.name, L"dualsense") || wcontains_ci(c.name, L"dualshock") ||
      wcontains_ci(c.name, L"wireless controller") || wcontains_ci(c.name, L"playstation") ||
      wcontains_ci(c.name, L"ps4")) {
    return WinmmFamily::sony;
  }
  if (c.vendor == 0x057Eu || wcontains_ci(c.name, L"pro controller") ||
      wcontains_ci(c.name, L"joy-con") || wcontains_ci(c.name, L"nintendo")) {
    return WinmmFamily::nintendo;
  }
  if (c.vendor == 0x046Du &&
      (c.product == 0xC216u || c.product == 0xC218u || c.product == 0xC219u ||
       (c.numButtons >= 12 && (wcontains_ci(c.name, L"dual action") || wcontains_ci(c.name, L"rumblepad") ||
                               wcontains_ci(c.name, L"f310") || wcontains_ci(c.name, L"f510") ||
                               wcontains_ci(c.name, L"f710"))))) {
    return WinmmFamily::logitechDirect;
  }
  return WinmmFamily::xboxGeneric;
}

inline int16_t norm_axis(uint32_t val, uint32_t lo, uint32_t hi, bool invert = false) {
  if (hi <= lo) { lo = 0; hi = 65535; }
  double t = double(int64_t(val) - int64_t(lo)) / double(hi - lo);
  t = std::clamp(t, 0.0, 1.0);
  if (invert) t = 1.0 - t;
  int s = int(std::lround((t * 2.0 - 1.0) * 32767.0));
  return int16_t(std::clamp(s, -32767, 32767));
}

inline uint8_t norm_trigger(uint32_t val, uint32_t lo, uint32_t hi) {
  if (hi <= lo) { lo = 0; hi = 65535; }
  double t = double(int64_t(val) - int64_t(lo)) / double(hi - lo);
  t = std::clamp(t, 0.0, 1.0);
  return uint8_t(std::clamp(int(std::lround(t * 255.0)), 0, 255));
}

// Translates raw WinMM joystick state into a canonical XInput-equivalent snapshot
// across PlayStation, Nintendo, Logitech D-mode, Xbox, 8BitDo, and generic pads.
inline PadSnapshot translate_winmm(const WinmmCaps& c, const WinmmRaw& r) {
  PadSnapshot out{};
  const WinmmFamily fam = classify_winmm(c);

  out.lx = norm_axis(r.x, c.xMin, c.xMax, false);
  out.ly = norm_axis(r.y, c.yMin, c.yMax, true);

  const bool hasZ = (c.caps & kCapHasZ) != 0;
  const bool hasR = (c.caps & kCapHasR) != 0;
  const bool hasU = (c.caps & kCapHasU) != 0;
  const bool hasV = (c.caps & kCapHasV) != 0;

  if (fam == WinmmFamily::xboxGeneric && hasZ && hasR && hasU && !hasV) {
    // Classic 5-axis Windows Xbox/XInput WinMM layout:
    // X/Y = left stick, U/R = right stick, Z = shared triggers (> mid LT, < mid RT).
    out.rx = norm_axis(r.u, c.uMin, c.uMax, false);
    out.ry = norm_axis(r.r, c.rMin, c.rMax, true);
    int16_t z = norm_axis(r.z, c.zMin, c.zMax, false);
    if (z > 512) out.lt = uint8_t(std::min(255, int(z) * 255 / 32767));
    if (z < -512) out.rt = uint8_t(std::min(255, int(-z) * 255 / 32767));
  } else {
    // 6-axis HID (DualSense/DS4/Switch/8BitDo/generic) or 4-axis DirectInput (Logitech D-mode).
    if (hasZ && hasR) {
      out.rx = norm_axis(r.z, c.zMin, c.zMax, false);
      out.ry = norm_axis(r.r, c.rMin, c.rMax, true);
    } else if (hasU && hasR) {
      out.rx = norm_axis(r.u, c.uMin, c.uMax, false);
      out.ry = norm_axis(r.r, c.rMin, c.rMax, true);
    } else if (hasZ && hasU) {
      out.rx = norm_axis(r.z, c.zMin, c.zMax, false);
      out.ry = norm_axis(r.u, c.uMin, c.uMax, true);
    }
    if (hasU && hasV) {
      out.lt = norm_trigger(r.v, c.vMin, c.vMax);
      out.rt = norm_trigger(r.u, c.uMin, c.uMax);
    }
  }

  auto map_buttons = [&](const uint16_t* table, size_t count) {
    for (size_t i = 0; i < count; ++i)
      if (table[i] && (r.buttons & (1u << i))) out.buttons |= table[i];
  };

  if (fam == WinmmFamily::sony || fam == WinmmFamily::logitechDirect) {
    // Square, Cross, Circle, Triangle, L1, R1, L2, R2, Share/Back, Options/Start, L3, R3
    constexpr uint16_t kSony[] = {
      kBtnX, kBtnA, kBtnB, kBtnY, kLShoulder, kRShoulder, 0, 0, kBack, kStart, kLThumb, kRThumb
    };
    map_buttons(kSony, sizeof(kSony) / sizeof(kSony[0]));
    if (out.lt < 16 && (r.buttons & (1u << 6))) out.lt = 255;
    if (out.rt < 16 && (r.buttons & (1u << 7))) out.rt = 255;
  } else if (fam == WinmmFamily::nintendo) {
    // Physical face positions: B(south)->A, A(east)->B, Y(west)->X, X(north)->Y
    constexpr uint16_t kNintendo[] = {
      kBtnA, kBtnB, kBtnX, kBtnY, kLShoulder, kRShoulder, 0, 0, kBack, kStart, kLThumb, kRThumb
    };
    map_buttons(kNintendo, sizeof(kNintendo) / sizeof(kNintendo[0]));
    if (out.lt < 16 && (r.buttons & (1u << 6))) out.lt = 255;
    if (out.rt < 16 && (r.buttons & (1u << 7))) out.rt = 255;
  } else if (c.numButtons >= 12 && !is_xinput_winmm_layout(c)) {
    // 12+-button generic 4-axis or 6-axis HID gamepad (buttons 6/7 are digital L2/R2)
    constexpr uint16_t kGeneric12[] = {
      kBtnA, kBtnB, kBtnX, kBtnY, kLShoulder, kRShoulder, 0, 0, kBack, kStart, kLThumb, kRThumb
    };
    map_buttons(kGeneric12, sizeof(kGeneric12) / sizeof(kGeneric12[0]));
    if (out.lt < 16 && (r.buttons & (1u << 6))) out.lt = 255;
    if (out.rt < 16 && (r.buttons & (1u << 7))) out.rt = 255;
  } else {
    // Standard 10-button Xbox/XInput WinMM layout
    constexpr uint16_t kXbox[] = {
      kBtnA, kBtnB, kBtnX, kBtnY, kLShoulder, kRShoulder, kBack, kStart, kLThumb, kRThumb
    };
    map_buttons(kXbox, sizeof(kXbox) / sizeof(kXbox[0]));
  }

  if (r.pov != kPovCentered && r.pov < 36000u) {
    if (r.pov <= 4500u || r.pov >= 31500u) out.buttons |= kDpadUp;
    if (r.pov >= 4500u && r.pov <= 13500u) out.buttons |= kDpadRight;
    if (r.pov >= 13500u && r.pov <= 22500u) out.buttons |= kDpadDown;
    if (r.pov >= 22500u && r.pov <= 31500u) out.buttons |= kDpadLeft;
  }
  return out;
}

// Console circular-to-square stick projection (matches T4 CL_GamepadMove):
// diagonal stick push produces full [-127, 127] forward/right speed so walking
// and sprinting diagonally feel identical to console / Plutonium.
inline void project_move_stick(float lx, float ly, int& outForward, int& outRight) {
  const float ax = std::fabs(lx), ay = std::fabs(ly);
  float scale = 127.0f;
  if (ax > 0.0f && ay > 0.0f) {
    const float ratio = ax < ay ? ax / ay : ay / ax;
    scale = 127.0f * std::sqrt(1.0f + ratio * ratio);
  }
  outForward = std::clamp(int(std::lround(ly * scale)), -127, 127);
  outRight = std::clamp(int(std::lround(lx * scale)), -127, 127);
}

// Single-axis left-stick menu navigator with engage/release hysteresis.
// D-pad presses take priority; diagonal pushes never fire two arrow keys at once.
enum class MenuDir { neutral, up, down, left, right };

inline MenuDir navigate_menu_stick(MenuDir prev, float lx, float ly, bool dpadPressed) {
  if (dpadPressed) return MenuDir::neutral;
  if ((prev == MenuDir::up && ly > 0.30f && std::fabs(lx) < ly + 0.15f) ||
      (prev == MenuDir::down && -ly > 0.30f && std::fabs(lx) < -ly + 0.15f) ||
      (prev == MenuDir::left && -lx > 0.30f && std::fabs(ly) < -lx + 0.15f) ||
      (prev == MenuDir::right && lx > 0.30f && std::fabs(ly) < lx + 0.15f)) {
    return prev;
  }
  if (std::max(std::fabs(lx), std::fabs(ly)) < 0.48f) return MenuDir::neutral;
  if (std::fabs(ly) >= std::fabs(lx)) return ly > 0.0f ? MenuDir::up : MenuDir::down;
  return lx > 0.0f ? MenuDir::right : MenuDir::left;
}

// Suppresses Display_MouseMove focus hijacking while navigating WaW menus with
// a controller, and immediately yields back to the mouse on real movement.
struct MenuCursorGuard {
  bool hasPos = false;
  float lastX = 0.0f, lastY = 0.0f;

  void anchor(float cx, float cy) {
    hasPos = true;
    lastX = cx;
    lastY = cy;
  }

  // Returns true to allow Display_MouseMove, false to suppress it.
  bool allow_mouse_move(float cx, float cy, bool& padInUse) {
    if (!padInUse) {
      anchor(cx, cy);
      return true;
    }
    if (!hasPos) {
      anchor(cx, cy);
      return false;
    }
    if ((std::fabs(cx - lastX) + std::fabs(cy - lastY)) > 6.0f) {
      padInUse = false;
      anchor(cx, cy);
      return true;
    }
    // Keep anchor fixed while suppressing so gradual real mouse movement
    // accumulates past 6 virtual px and cleanly restores mouse control.
    return false;
  }
};

// Maps T4 weaponstate_t into IW-Pad's MW2 weaponState conventions:
// T4 reload states are 7..11 (IW-Pad checks 8..12) and bipod states are 26..28
// (IW-Pad treats 26..28 as stunned and disables aim assist).
inline int map_waw_weapon_state(int ws) {
  if (ws >= 7 && ws <= 11) return 8;
  if (ws >= 26 && ws <= 28) return 0;
  return ws;
}

}  // namespace waw_input
