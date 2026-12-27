// SPDX-License-Identifier: GPL-3.0-only
// Universal controller polling, Wine-accurate WinMM translation, and stick/menu
// helpers shared across all IW-Pad titles (32-bit and 64-bit).
// Kept free of Windows API calls so offline unit tests can exercise every path.
#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdlib>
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

inline bool has_stick_delta(const PadSnapshot& cur, const PadSnapshot& base, int thresh) {
  return std::abs(int(cur.lx) - int(base.lx)) > thresh ||
         std::abs(int(cur.ly) - int(base.ly)) > thresh ||
         std::abs(int(cur.rx) - int(base.rx)) > thresh ||
         std::abs(int(cur.ry) - int(base.ry)) > thresh;
}

inline bool has_delta_activity(const PadSnapshot& cur, const PadSnapshot& base, bool hasBase) {
  if (!hasBase) {
    // On first observation, accept deliberate button presses, deep triggers, or
    // large stick deflections (>50%) while ignoring worn-stick drift (~7000-12000).
    auto strong = [](int16_t v) { return v > 16000 || v < -16000; };
    return cur.buttons != 0 || cur.lt > 128 || cur.rt > 128 ||
           strong(cur.lx) || strong(cur.ly) || strong(cur.rx) || strong(cur.ry);
  }
  const uint16_t freshBtn = uint16_t(cur.buttons & ~base.buttons);
  const bool freshTrig = (cur.lt > 64 && std::abs(int(cur.lt) - int(base.lt)) > 36) ||
                         (cur.rt > 64 && std::abs(int(cur.rt) - int(base.rt)) > 36);
  return freshBtn != 0 || freshTrig || has_stick_delta(cur, base, 8000);
}

// Tracks all four XInput slots so controllers on slots 1-3, hot-plugged pads,
// setups with an idle/virtual device on slot 0, and worn sticks with static drift
// all work cleanly without restarting.
struct XInputSelector {
  int slot = -1;
  uint32_t nextScan = 0;
  bool everLogged = false;
  PadSnapshot base[4]{};
  bool hasBase[4]{};

  template <class PollFn, class LogFn>
  bool poll(uint32_t now, PollFn&& pollSlot, LogFn&& log, PadSnapshot& out) {
    out = {};
    bool connected = false;
    if (slot >= 0 && pollSlot(slot, out)) {
      connected = true;
      if (!hasBase[slot]) {
        base[slot] = out;
        hasBase[slot] = true;
      }
      // Keep the active slot immediately when the player is pressing buttons,
      // pulling triggers, or holding sticks away from its resting baseline.
      const bool activeInput =
          out.buttons != 0 ||
          (out.lt > 30 && (base[slot].lt <= 30 || std::abs(int(out.lt) - int(base[slot].lt)) > 24)) ||
          (out.rt > 30 && (base[slot].rt <= 30 || std::abs(int(out.rt) - int(base[slot].rt)) > 24)) ||
          has_stick_delta(out, base[slot], 6500);
      if (activeInput) return true;
      if (int32_t(now - nextScan) < 0) return true;
      nextScan = now + 100;
      for (int i = 0; i < 4; ++i) {
        if (i == slot) continue;
        PadSnapshot alt{};
        if (!pollSlot(i, alt)) {
          hasBase[i] = false;
          continue;
        }
        const bool altActive = has_delta_activity(alt, base[i], hasBase[i]);
        if (!hasBase[i]) {
          base[i] = alt;
          hasBase[i] = true;
        }
        if (altActive) {
          slot = i;
          out = alt;
          everLogged = true;
          log("switched to XInput pad in slot %d", i);
          return true;
        }
      }
      return true;
    }

    // Active slot disconnected: clear its baseline and check other slots immediately.
    bool immediate = slot >= 0;
    if (slot >= 0 && slot < 4) hasBase[slot] = false;
    slot = -1;
    if (!immediate && int32_t(now - nextScan) < 0) return false;
    nextScan = now + 250;
    int first = -1;
    PadSnapshot firstSnap{};
    for (int i = 0; i < 4; ++i) {
      PadSnapshot cand{};
      if (!pollSlot(i, cand)) {
        hasBase[i] = false;
        continue;
      }
      if (first < 0) { first = i; firstSnap = cand; }
      const bool candActive = has_delta_activity(cand, base[i], hasBase[i]);
      if (!hasBase[i]) {
        base[i] = cand;
        hasBase[i] = true;
      }
      if (candActive) {
        slot = i;
        out = cand;
        everLogged = true;
        log("pad in slot %d", i);
        return true;
      }
    }
    if (first >= 0) {
      slot = first;
      out = firstSnap;
      everLogged = true;
      log("pad in slot %d", first);
      connected = true;
    }
    return connected;
  }
};

// Arbitrates between XInput (preferred, slots 0-3) and WinMM fallback so a
// WinMM-only pad works even if an idle/virtual/drifting XInput slot is present,
// while static off-center axes or resting-high triggers on flight sticks/pedals
// cannot hijack XInput.
struct DualPadArbitrator {
  bool preferWinmm = false;
  bool winmmBaselineValid = false;
  bool winmmLtArmed = false;
  bool winmmRtArmed = false;
  uint16_t lastWinmmButtons = 0;
  uint8_t lastWinmmLt = 0, lastWinmmRt = 0;
  int16_t baseWinmmLx = 0, baseWinmmLy = 0, baseWinmmRx = 0, baseWinmmRy = 0;
  bool xBaselineValid = false;
  PadSnapshot xBase{};
  uint32_t nextProbe = 0;

  void record_winmm_baseline(const PadSnapshot& wSnap) {
    lastWinmmButtons = wSnap.buttons;
    lastWinmmLt = wSnap.lt;
    lastWinmmRt = wSnap.rt;
    winmmLtArmed = (wSnap.lt <= 64);
    winmmRtArmed = (wSnap.rt <= 64);
    baseWinmmLx = wSnap.lx;
    baseWinmmLy = wSnap.ly;
    baseWinmmRx = wSnap.rx;
    baseWinmmRy = wSnap.ry;
    winmmBaselineValid = true;
  }

  void clear_winmm_baseline() {
    lastWinmmButtons = 0;
    lastWinmmLt = 0;
    lastWinmmRt = 0;
    winmmLtArmed = false;
    winmmRtArmed = false;
    baseWinmmLx = baseWinmmLy = baseWinmmRx = baseWinmmRy = 0;
    winmmBaselineValid = false;
  }

  template <class PollXInput, class PollWinmm>
  bool poll(uint32_t now, PollXInput&& pollXInput, PollWinmm&& pollWinmm, PadSnapshot& out) {
    out = {};
    PadSnapshot xSnap{};
    const bool hasX = pollXInput(xSnap);
    if (!hasX) {
      xBaselineValid = false;
    } else if (!xBaselineValid) {
      xBase = xSnap;
      xBaselineValid = true;
    }

    const bool xRealActivity =
        hasX &&
        (xSnap.buttons != 0 ||
         (xSnap.lt > 30 && (xBase.lt <= 30 || std::abs(int(xSnap.lt) - int(xBase.lt)) > 24)) ||
         (xSnap.rt > 30 && (xBase.rt <= 30 || std::abs(int(xSnap.rt) - int(xBase.rt)) > 24)) ||
         has_stick_delta(xSnap, xBase, 8000));

    if (preferWinmm) {
      // Only let XInput reclaim control on genuine new activity (never static drift).
      const bool xFresh =
          hasX &&
          (((xSnap.buttons & ~xBase.buttons) != 0) ||
           (xBase.buttons == 0 && xSnap.buttons != 0) ||
           (xSnap.lt > 64 && std::abs(int(xSnap.lt) - int(xBase.lt)) > 36) ||
           (xSnap.rt > 64 && std::abs(int(xSnap.rt) - int(xBase.rt)) > 36) ||
           has_stick_delta(xSnap, xBase, 9000));
      if (xFresh) {
        preferWinmm = false;
        out = xSnap;
        return true;
      }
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
      clear_winmm_baseline();
    } else if (xRealActivity) {
      out = xSnap;
      return true;
    }

    if (!hasX) {
      PadSnapshot wSnap{};
      if (pollWinmm(wSnap)) {
        if (!winmmBaselineValid) record_winmm_baseline(wSnap);
        else {
          lastWinmmButtons = wSnap.buttons;
          lastWinmmLt = wSnap.lt;
          lastWinmmRt = wSnap.rt;
        }
        out = wSnap;
        return true;
      }
      clear_winmm_baseline();
      return false;
    }

    // XInput slot is present but idle/drifting: probe WinMM every 32 ms so fast
    // button taps (~50 ms), triggers, and stick movements are never dropped.
    if (int32_t(now - nextProbe) >= 0) {
      nextProbe = now + 32;
      PadSnapshot wSnap{};
      if (pollWinmm(wSnap)) {
        if (!winmmBaselineValid) {
          record_winmm_baseline(wSnap);
        } else {
          if (wSnap.lt <= 64) winmmLtArmed = true;
          if (wSnap.rt <= 64) winmmRtArmed = true;
          const uint16_t newlyPressed = uint16_t(wSnap.buttons & ~lastWinmmButtons);
          const bool newlyLt = winmmLtArmed && wSnap.lt > 100;
          const bool newlyRt = winmmRtArmed && wSnap.rt > 100;
          if (newlyLt) winmmLtArmed = false;
          if (newlyRt) winmmRtArmed = false;
          const bool newlyTrigger = newlyLt || newlyRt;
          const bool movedStick =
              std::abs(int(wSnap.lx) - int(baseWinmmLx)) > 11000 ||
              std::abs(int(wSnap.ly) - int(baseWinmmLy)) > 11000 ||
              std::abs(int(wSnap.rx) - int(baseWinmmRx)) > 11000 ||
              std::abs(int(wSnap.ry) - int(baseWinmmRy)) > 11000;
          lastWinmmButtons = wSnap.buttons;
          lastWinmmLt = wSnap.lt;
          lastWinmmRt = wSnap.rt;
          if (newlyPressed != 0 || newlyTrigger || movedStick) {
            preferWinmm = true;
            out = wSnap;
            return true;
          }
        }
      } else {
        clear_winmm_baseline();
      }
    }
    out = xSnap;
    return true;
  }
};

enum class WinmmFamily { xboxGeneric, sony, sonyDs3, nintendo, logitechDirect };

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

// Captures initial per-axis resting positions for a WinMM joystick so:
//  1) 6-axis non-Sony Wine gamepads (XInput HID Z=LT/R=RT/V=RX/U=RY or SDL
//     unmapped Z=RX/V=RY/U=LT/R=RT) are distinguished from Sony DS4/DualSense
//     raw HID (Z=RX/R=RY/V=L2/U=R2);
//  2) Triggers resting at 0x0000, 0x8000 (mid), or 0xFFFF (inverted max) all
//     normalize cleanly to 0 at rest and 255 when fully pulled.
struct WinmmBaseline {
  enum class SixAxisMode { sonyZRS_VLT_URT, xinputZLT_RRT_VRS_URS, sdlZRX_RRT_ULT_VRY };
  bool valid = false;
  uint32_t x0 = 32768, y0 = 32768, z0 = 32768, r0 = 32768, u0 = 0, v0 = 0;
  SixAxisMode sixAxis = SixAxisMode::sonyZRS_VLT_URT;

  void reset() { *this = {}; }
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

inline bool is_wine_winmm(const WinmmCaps& c) {
  return wcontains_ci(c.name, L"wine joystick");
}

// Wine exposes XInput-mapped controllers (including DS4/DualSense/Switch via
// WineBus SDL + winexinput.sys) through WinMM with their original USB VID/PID
// and the 5-axis XInput layout (X/Y LS, U/R RS, shared Z triggers, no V).
// Allow up to 16 buttons so Xbox Series (Share) / Elite (paddles) / 8BitDo
// X-mode pads keep the Xbox button layout instead of falling into kGeneric12.
inline bool is_xinput_winmm_layout(const WinmmCaps& c) {
  const bool hasZ = (c.caps & kCapHasZ) != 0;
  const bool hasR = (c.caps & kCapHasR) != 0;
  const bool hasU = (c.caps & kCapHasU) != 0;
  const bool hasV = (c.caps & kCapHasV) != 0;
  return hasZ && hasR && hasU && !hasV && c.numAxes <= 5 && c.numButtons >= 8 && c.numButtons <= 16;
}

// Licensed and third-party wired/BT PS4 & PS5 controllers use the 6-axis,
// 13-14+ button DS4 HID layout even when Wine's WinMM driver always sets
// szPname to "Wine joystick driver".
inline bool is_ps4_hid_vendor(const WinmmCaps& c) {
  switch (c.vendor) {
    case 0x054Cu:  // Sony (excluding DS3 0x0268)
      return c.product != 0x0268u;
    case 0x044Fu:  // Thrustmaster eSwap PS4
    case 0x0738u:  // Mad Catz PS4
    case 0x0C12u:  // Zeroplus / Brook / PS4 USB clones
    case 0x0E6Fu:  // PDP / Victrix PS4
    case 0x0F0Du:  // HORI PS4/PS5
    case 0x1038u:  // SteelSeries PS4
    case 0x11C0u:  // Snakebyte / Betop PS4
    case 0x146Bu:  // Nacon / Bigben PS4/PS5
    case 0x1F4Fu:  // Mayflash / PS4 adapter
    case 0x20BCu:  // Snakebyte / Betop PS4
    case 0x20D6u:  // PowerA PS4
    case 0x2563u:  // ShenZhen ShanWan PS4 clones
    case 0x25F0u:  // Gioteck PS4
    case 0x2C22u:  // Qanba PS4/PS5
    case 0x2E95u:  // Scuf PS4
    case 0x2F24u:  // Qanba / Victrix PS4 clones
    case 0x3285u:  // Nacon / PS4/PS5 clones
    case 0x7545u:  // Generic PS4 USB clones
    case 0x9886u:  // Astro C40 PS4
      return true;
    case 0x1532u:  // Razer Raiju / Panthera / Wolverine PS4/PS5
      return c.product == 0x0401u || (c.product >= 0x1000u && c.product <= 0x101Fu);
    default:
      return false;
  }
}

inline bool is_playstation_caps(const WinmmCaps& c) {
  if (c.vendor == 0x054Cu) return true;
  const bool sixAxisDs4Shape = (c.caps & (kCapHasZ | kCapHasR | kCapHasU | kCapHasV)) ==
                                   (kCapHasZ | kCapHasR | kCapHasU | kCapHasV) &&
                               c.numButtons >= 13;
  if (sixAxisDs4Shape && is_ps4_hid_vendor(c)) return true;
  return wcontains_ci(c.name, L"dualsense") || wcontains_ci(c.name, L"dualshock") ||
         wcontains_ci(c.name, L"wireless controller") || wcontains_ci(c.name, L"playstation") ||
         wcontains_ci(c.name, L"ps4") || wcontains_ci(c.name, L"ps5");
}

inline WinmmFamily classify_winmm(const WinmmCaps& c) {
  if (is_xinput_winmm_layout(c)) {
    return WinmmFamily::xboxGeneric;
  }
  if (c.vendor == 0x054Cu && c.product == 0x0268u) {
    return WinmmFamily::sonyDs3;
  }
  if (c.vendor == 0x18D1u && c.product == 0x9400u) {  // Google Stadia
    return WinmmFamily::xboxGeneric;
  }
  const bool sixAxisDs4Shape = (c.caps & (kCapHasZ | kCapHasR | kCapHasU | kCapHasV)) ==
                                   (kCapHasZ | kCapHasR | kCapHasU | kCapHasV) &&
                               c.numButtons >= 13;
  if (c.vendor == 0x054Cu || (sixAxisDs4Shape && is_ps4_hid_vendor(c)) ||
      wcontains_ci(c.name, L"dualsense") || wcontains_ci(c.name, L"dualshock") ||
      wcontains_ci(c.name, L"wireless controller") || wcontains_ci(c.name, L"playstation") ||
      wcontains_ci(c.name, L"ps4") || wcontains_ci(c.name, L"ps5")) {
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

inline double axis_unit(uint32_t val, uint32_t lo, uint32_t hi) {
  if (hi <= lo) { lo = 0; hi = 65535; }
  double t = double(int64_t(val) - int64_t(lo)) / double(hi - lo);
  return std::clamp(t, 0.0, 1.0);
}

inline int16_t norm_axis(uint32_t val, uint32_t lo, uint32_t hi, bool invert = false) {
  double t = axis_unit(val, lo, hi);
  if (invert) t = 1.0 - t;
  int s = int(std::lround((t * 2.0 - 1.0) * 32767.0));
  return int16_t(std::clamp(s, -32767, 32767));
}

inline uint8_t norm_trigger(uint32_t val, uint32_t lo, uint32_t hi) {
  double t = axis_unit(val, lo, hi);
  return uint8_t(std::clamp(int(std::lround(t * 255.0)), 0, 255));
}

inline uint8_t norm_trigger_baseline(uint32_t val, uint32_t lo, uint32_t hi,
                                     uint32_t restVal, bool hasBaseline) {
  if (!hasBaseline) return norm_trigger(val, lo, hi);
  const double t = axis_unit(val, lo, hi);
  const double tr = axis_unit(restVal, lo, hi);
  if (tr <= 0.15) {
    if (t <= tr + 0.02) return 0;
    const double d = (t - tr) / std::max(0.05, 1.0 - tr);
    return uint8_t(std::clamp(int(std::lround(d * 255.0)), 0, 255));
  }
  if (tr >= 0.85) {
    if (t >= tr - 0.02) return 0;
    const double d = (tr - t) / std::max(0.05, tr);
    return uint8_t(std::clamp(int(std::lround(d * 255.0)), 0, 255));
  }
  if (tr >= 0.35 && tr <= 0.65) {
    const double dist = std::fabs(t - tr);
    if (dist <= 0.06) return 0;
    const double span = std::max(0.05, std::min(tr, 1.0 - tr));
    const double d = (dist - 0.06) / std::max(0.05, span - 0.06);
    return uint8_t(std::clamp(int(std::lround(d * 255.0)), 0, 255));
  }
  return norm_trigger(val, lo, hi);
}

// Translates raw WinMM joystick state into a canonical XInput-equivalent snapshot
// across PlayStation (DS3/DS4/DualSense/3rd-party), Nintendo, Logitech D/X-mode,
// Xbox, 8BitDo, Stadia, and generic pads under Wine's winmm.dll usage_mappings:
//   AXIS_X=X, AXIS_Y=Y, AXIS_Z=Z, AXIS_R=Rz(or Ry), AXIS_U=Ry(or Rx), AXIS_V=Rx.
inline PadSnapshot translate_winmm(const WinmmCaps& c, const WinmmRaw& r, WinmmBaseline* base = nullptr) {
  PadSnapshot out{};
  const WinmmFamily fam = classify_winmm(c);

  out.lx = norm_axis(r.x, c.xMin, c.xMax, false);
  out.ly = norm_axis(r.y, c.yMin, c.yMax, true);

  const bool hasZ = (c.caps & kCapHasZ) != 0;
  const bool hasR = (c.caps & kCapHasR) != 0;
  const bool hasU = (c.caps & kCapHasU) != 0;
  const bool hasV = (c.caps & kCapHasV) != 0;

  if (base && !base->valid) {
    base->x0 = r.x; base->y0 = r.y; base->z0 = r.z;
    base->r0 = r.r; base->u0 = r.u; base->v0 = r.v;
    base->sixAxis = WinmmBaseline::SixAxisMode::sonyZRS_VLT_URT;
    if (hasZ && hasR && hasU && hasV && fam != WinmmFamily::sony && fam != WinmmFamily::sonyDs3) {
      const double tz = axis_unit(r.z, c.zMin, c.zMax);
      const double tr = axis_unit(r.r, c.rMin, c.rMax);
      const double tu = axis_unit(r.u, c.uMin, c.uMax);
      const double tv = axis_unit(r.v, c.vMin, c.vMax);
      auto centered = [](double t) { return t >= 0.35 && t <= 0.65; };
      auto atEdge = [](double t) { return t <= 0.15 || t >= 0.85; };
      if (atEdge(tz) && atEdge(tr) && centered(tu) && centered(tv)) {
        // Wine hid_device_add_gamepad / 6-axis XInput HID: Z=LT, R=RT, V=RX, U=RY
        base->sixAxis = WinmmBaseline::SixAxisMode::xinputZLT_RRT_VRS_URS;
      } else if (centered(tz) && atEdge(tr) && atEdge(tu) && centered(tv)) {
        // WineBus SDL unmapped 6-axis: Z=RX, V=RY, U=LT, R=RT
        base->sixAxis = WinmmBaseline::SixAxisMode::sdlZRX_RRT_ULT_VRY;
      }
    }
    base->valid = true;
  }

  const bool useBase = base && base->valid;
  if (fam == WinmmFamily::xboxGeneric && hasZ && hasR && hasU && !hasV) {
    // 5-axis Windows/Wine winexinput.sys layout:
    // X/Y = left stick, U/R = right stick, Z = shared triggers (> mid LT, < mid RT).
    out.rx = norm_axis(r.u, c.uMin, c.uMax, false);
    out.ry = norm_axis(r.r, c.rMin, c.rMax, true);
    int16_t z = norm_axis(r.z, c.zMin, c.zMax, false);
    if (z > 512) out.lt = uint8_t(std::min(255, int(z) * 255 / 32767));
    if (z < -512) out.rt = uint8_t(std::min(255, int(-z) * 255 / 32767));
  } else if (hasZ && hasU && hasV && !hasR) {
    // 5-axis Wine HID variant where XInput Rx/Ry map to V/U and Z is shared triggers
    // (without this branch, Z would land on rx and leave horizontal look dead).
    out.rx = norm_axis(r.v, c.vMin, c.vMax, false);
    out.ry = norm_axis(r.u, c.uMin, c.uMax, true);
    int16_t z = norm_axis(r.z, c.zMin, c.zMax, false);
    if (z > 512) out.lt = uint8_t(std::min(255, int(z) * 255 / 32767));
    if (z < -512) out.rt = uint8_t(std::min(255, int(-z) * 255 / 32767));
  } else if (hasZ && hasR && hasU && hasV && useBase &&
             base->sixAxis == WinmmBaseline::SixAxisMode::xinputZLT_RRT_VRS_URS) {
    out.rx = norm_axis(r.v, c.vMin, c.vMax, false);
    out.ry = norm_axis(r.u, c.uMin, c.uMax, true);
    out.lt = norm_trigger_baseline(r.z, c.zMin, c.zMax, base->z0, true);
    out.rt = norm_trigger_baseline(r.r, c.rMin, c.rMax, base->r0, true);
  } else if (hasZ && hasR && hasU && hasV && useBase &&
             base->sixAxis == WinmmBaseline::SixAxisMode::sdlZRX_RRT_ULT_VRY) {
    out.rx = norm_axis(r.z, c.zMin, c.zMax, false);
    out.ry = norm_axis(r.v, c.vMin, c.vMax, true);
    out.lt = norm_trigger_baseline(r.u, c.uMin, c.uMax, base->u0, true);
    out.rt = norm_trigger_baseline(r.r, c.rMin, c.rMax, base->r0, true);
  } else {
    // 6-axis Sony DS4/DualSense/PS4 clones (Wine winmm: Z=RX, R=RY, V=Rx=L2, U=Ry=R2)
    // or 4-axis HID/DirectInput (Switch Pro, Logitech D-mode, generic).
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
      out.lt = norm_trigger_baseline(r.v, c.vMin, c.vMax, useBase ? base->v0 : 0, useBase);
      out.rt = norm_trigger_baseline(r.u, c.uMin, c.uMax, useBase ? base->u0 : 0, useBase);
    }
  }

  auto map_buttons = [&](const uint16_t* table, size_t count) {
    for (size_t i = 0; i < count; ++i)
      if (table[i] && (r.buttons & (1u << i))) out.buttons |= table[i];
  };

  if (fam == WinmmFamily::sonyDs3) {
    // Sony DualShock 3 raw HID button bit order:
    // 0:Select 1:L3 2:R3 3:Start 4:Up 5:Right 6:Down 7:Left 8:L2 9:R2 10:L1 11:R1 12:Tri 13:Cir 14:Cross 15:Sq
    constexpr uint16_t kDs3[] = {
      kBack, kLThumb, kRThumb, kStart, kDpadUp, kDpadRight, kDpadDown, kDpadLeft,
      0, 0, kLShoulder, kRShoulder, kBtnY, kBtnB, kBtnA, kBtnX
    };
    map_buttons(kDs3, sizeof(kDs3) / sizeof(kDs3[0]));
    if (out.lt < 16 && (r.buttons & (1u << 8))) out.lt = 255;
    if (out.rt < 16 && (r.buttons & (1u << 9))) out.rt = 255;
  } else if (fam == WinmmFamily::sony || fam == WinmmFamily::logitechDirect) {
    // Square, Cross, Circle, Triangle, L1, R1, L2, R2, Share/Back, Options/Start, L3, R3
    constexpr uint16_t kSony[] = {
      kBtnX, kBtnA, kBtnB, kBtnY, kLShoulder, kRShoulder, 0, 0, kBack, kStart, kLThumb, kRThumb
    };
    map_buttons(kSony, sizeof(kSony) / sizeof(kSony[0]));
    if (fam == WinmmFamily::sony && (r.buttons & (1u << 13))) out.buttons |= kBack;  // Touchpad click -> Back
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
  } else if (is_xinput_winmm_layout(c)) {
    // 5-axis Xbox/XInput WinMM layout (10-16 buttons; bits 0..9 match XInput order)
    constexpr uint16_t kXbox[] = {
      kBtnA, kBtnB, kBtnX, kBtnY, kLShoulder, kRShoulder, kBack, kStart, kLThumb, kRThumb
    };
    map_buttons(kXbox, sizeof(kXbox) / sizeof(kXbox[0]));
  } else if (c.numButtons >= 12) {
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

// Returns the live XInput slot for rumble whenever XInput has an attached pad,
// preserving rumble across transient WinMM probes on the same WineBus device.
inline int active_xinput_slot(int xinputSlot, bool connected) {
  return (connected && xinputSlot >= 0 && xinputSlot < 4) ? xinputSlot : -1;
}

// Maps T4 weaponstate_t into IW-Pad's MW2 weaponState conventions:
// T4 reload states are 7..11 (IW-Pad checks 8..12), T4 WEAPON_MELEE_INIT is 12
// (must not alias MW2 WEAPON_RELOAD_END = 12 and suppress melee/fire rumble),
// and T4 bipod states are 26..28 (IW-Pad treats 26..28 as stunned).
inline int map_waw_weapon_state(int ws) {
  if (ws >= 7 && ws <= 11) return 8;
  if (ws == 12) return 13;
  if (ws >= 26 && ws <= 28) return 0;
  return ws;
}

}  // namespace waw_input
