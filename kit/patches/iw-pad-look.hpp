// SPDX-License-Identifier: GPL-3.0-only
// Hardened look / aim-assist math (eliminating NaN/Inf latches, unbounded
// angle loops, lock-on yaw blowups, and float32 yaw precision loss), plus
// alphanumeric inline glyph pointer & text-width safety helpers.
// Kept free of Windows API calls so offline unit tests can exercise every path.
#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>

namespace iwpad_look {

// --- Bounded, NaN-safe angle & look tracking math

inline float sanitize_finite(float v, float fallback) {
  return std::isfinite(v) ? v : fallback;
}

inline float sanitize_clamped(float v, float lo, float hi, float fallback) {
  if (!std::isfinite(v)) return fallback;
  return std::clamp(v, lo, hi);
}

inline float sanitize_positive(float v, float minVal, float maxVal, float fallback) {
  if (!std::isfinite(v) || v < minVal) return fallback;
  return std::fmin(v, maxVal);
}

inline float angle_norm360(float a) {
  if (!std::isfinite(a)) return 0.0f;
  a = std::fmod(a, 360.0f);
  return a < 0.0f ? a + 360.0f : a;
}

inline float angle_sub(float a, float b) {
  if (!std::isfinite(a) || !std::isfinite(b)) return 0.0f;
  float d = std::fmod(a - b + 180.0f, 360.0f);
  return (d < 0.0f ? d + 360.0f : d) - 180.0f;
}

inline float diff_track(float tgt, float cur, float rate, float dt) {
  if (!std::isfinite(tgt) || !std::isfinite(cur) || !std::isfinite(rate) || !std::isfinite(dt) || dt <= 0.0f)
    return std::isfinite(cur) ? cur : 0.0f;
  float d = tgt - cur;
  float step = rate * d * dt;
  if (std::fabs(d) <= 0.001f || std::fabs(step) >= std::fabs(d)) return tgt;
  return cur + step;
}

// Bounded replacement for the original while-loop diff_track_angle: never hangs
// or loses precision on large or non-finite angles.
inline float diff_track_angle(float tgt, float cur, float rate, float dt) {
  if (!std::isfinite(tgt) || !std::isfinite(cur)) return 0.0f;
  if (!std::isfinite(rate) || !std::isfinite(dt) || dt <= 0.0f) return angle_norm360(cur);
  float diff = angle_sub(tgt, cur);
  float step = rate * diff * dt;
  if (std::fabs(diff) <= 0.001f || std::fabs(step) >= std::fabs(diff)) return angle_norm360(tgt);
  return angle_norm360(cur + step);
}

// NaN-safe linear acceleration ramp: recovers cleanly if `cur` was ever
// non-finite or negative instead of latching NaN permanently across frames.
inline float linear_track(float tgt, float cur, float rate, float dt) {
  if (!std::isfinite(tgt) || tgt < 0.0f) tgt = 0.0f;
  if (!std::isfinite(cur) || cur < 0.0f) cur = 0.0f;
  if (!std::isfinite(rate) || rate <= 0.0f || !std::isfinite(dt) || dt <= 0.0f) return tgt;
  float err = tgt - cur;
  float step = (err <= 0.0f ? -rate : rate) * dt;
  if (std::fabs(err) <= 0.001f || std::fabs(step) >= std::fabs(err)) return tgt;
  return cur + step;
}

inline float sanitize_delta(float v) {
  if (!std::isfinite(v) || v < 0.0f || v > 10000.0f) return 0.0f;
  return v;
}

// Keeps viewPitch and viewYaw finite and prevents float32 ULP precision
// collapse on unclamped viewYaw after large cumulative rotation or spikes.
// Wrapping by an exact multiple of 360.0 leaves ANGLE2SHORT(yaw) bit-identical.
inline bool sanitize_view_angles(float& pitch, float& yaw) {
  bool recovered = false;
  if (!std::isfinite(pitch)) {
    pitch = 0.0f;
    recovered = true;
  }
  if (!std::isfinite(yaw)) {
    yaw = 0.0f;
    recovered = true;
  } else if (std::fabs(yaw) > 3600.0f) {
    yaw -= std::trunc(yaw / 360.0f) * 360.0f;
  }
  return recovered;
}

struct LookStepParams {
  float stickX = 0.0f;  // horizontal look input [-1, 1] (+ = right)
  float stickY = 0.0f;  // vertical look input [-1, 1] (+ = up)
  float dt = 0.0f;
  float graphScale = 1.0f;
  bool scaleViewAxis = true;
  bool accelEnabled = true;
  bool invertPitch = false;
  float fovScale = 1.0f;
  float sensitivity = 1.0f;
  float adsLerp = 0.0f;
  float slowPitch = 1.0f;
  float slowYaw = 1.0f;
  float ratePitch = 90.0f;
  float ratePitchAds = 55.0f;
  float rateYaw = 260.0f;
  float rateYawAds = 90.0f;
  float accelLerp = 1200.0f;
};

struct LookStepResult {
  float deltaPitch = 0.0f;
  float deltaYaw = 0.0f;
  float effRatePitch = 0.0f;
  float effRateYaw = 0.0f;
  bool recoveredState = false;
};

// Pure, finite-guarded look integration step. Updates `pd`, `yd`, `pitch`, `yaw`
// and guarantees horizontal yaw can never latch to NaN, zero out on bad dvars,
// or lose float32 precision while vertical pitch continues working.
inline LookStepResult compute_look_step(const LookStepParams& p,
                                        float& pd, float& yd,
                                        float& pitch, float& yaw) {
  LookStepResult res{};
  const float prevPd = pd, prevYd = yd;
  pd = sanitize_delta(pd);
  yd = sanitize_delta(yd);
  if (pd != prevPd || yd != prevYd) res.recoveredState = true;
  if (sanitize_view_angles(pitch, yaw)) res.recoveredState = true;

  if (!std::isfinite(p.dt) || p.dt <= 0.0f) return res;
  const float dt = std::fmin(p.dt, 0.1f);

  float px = sanitize_clamped(p.stickY, -1.0f, 1.0f, 0.0f);
  float yx = sanitize_clamped(p.stickX, -1.0f, 1.0f, 0.0f);
  const float gScale = sanitize_clamped(p.graphScale, 0.0f, 2.0f, 1.0f);
  px *= gScale;
  yx *= gScale;

  if (p.scaleViewAxis) {
    const float ap = std::fabs(px), ay = std::fabs(yx);
    if (ap <= ay) {
      px *= std::clamp(1.0f - (ay - ap), 0.0f, 1.0f);
    } else {
      yx *= std::clamp(1.0f - (ap - ay), 0.0f, 1.0f);
    }
  }

  const float ads = sanitize_clamped(p.adsLerp, 0.0f, 1.0f, 0.0f);
  const float fov = sanitize_positive(p.fovScale, 0.05f, 4.0f, 1.0f);
  const float sens = sanitize_positive(p.sensitivity, 0.1f, 5.0f, 1.0f);
  const float slowP = sanitize_clamped(p.slowPitch, 0.05f, 1.0f, 1.0f);
  const float slowY = sanitize_clamped(p.slowYaw, 0.05f, 1.0f, 1.0f);
  const float rP = sanitize_positive(p.ratePitch, 1.0f, 2000.0f, 90.0f);
  const float rPAds = sanitize_positive(p.ratePitchAds, 1.0f, 2000.0f, 55.0f);
  const float rY = sanitize_positive(p.rateYaw, 1.0f, 2000.0f, 260.0f);
  const float rYAds = sanitize_positive(p.rateYawAds, 1.0f, 2000.0f, 90.0f);

  const float rateP = (rP + (rPAds - rP) * ads) * fov * sens * slowP;
  const float rateY = (rY + (rYAds - rY) * ads) * fov * sens * slowY;
  res.effRatePitch = rateP;
  res.effRateYaw = rateY;

  const float dP = std::fabs(px) * rateP;
  const float dY = std::fabs(yx) * rateY;

  if (p.accelEnabled) {
    const float accel = sanitize_positive(p.accelLerp, 100.0f, 20000.0f, 1200.0f) * sens;
    pd = dP <= pd ? dP : linear_track(dP, pd, accel, dt);
    yd = dY <= yd ? dY : linear_track(dY, yd, accel, dt);
  } else {
    pd = dP;
    yd = dY;
  }
  pd = sanitize_delta(pd);
  yd = sanitize_delta(yd);

  const float invert = p.invertPitch ? -1.0f : 1.0f;
  res.deltaPitch = -pd * dt * (px >= 0.0f ? 1.0f : -1.0f) * invert;
  res.deltaYaw = -yd * dt * (yx >= 0.0f ? 1.0f : -1.0f);
  pitch += res.deltaPitch;
  yaw += res.deltaYaw;
  if (sanitize_view_angles(pitch, yaw)) res.recoveredState = true;
  return res;
}

// Finite-guarded lock-on angular tracking rates (prevents close-range distSqr
// division blowup or NaN target velocity from corrupting horizontal viewYaw).
inline bool compute_lockon_rates(float distSqr, const float targetVel[3],
                                 const float playerVel[3], const float axisUp[3],
                                 const float axisLeft[3], float strength,
                                 float& outRp, float& outRy) {
  outRp = outRy = 0.0f;
  if (!std::isfinite(distSqr) || distSqr <= 0.0f || !std::isfinite(strength) || strength <= 0.0f)
    return false;
  for (int i = 0; i < 3; ++i) {
    if (!std::isfinite(targetVel[i]) || !std::isfinite(playerVel[i]) ||
        !std::isfinite(axisUp[i]) || !std::isfinite(axisLeft[i]))
      return false;
  }
  auto dot3 = [](const float a[3], const float b[3]) {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
  };
  // Clamp minimum distance to 32 units (~0.8 m) so melee/banzai range targets
  // cannot divide by near-zero arc and explode viewYaw.
  const float dist = std::fmax(std::sqrt(distSqr), 32.0f);
  const float arc = dist * 3.14159265f;
  const float s = std::clamp(strength, 0.0f, 2.0f);
  const float rp = (dot3(targetVel, axisUp) - dot3(playerVel, axisUp)) / arc * 180.0f * s;
  const float ry = (dot3(targetVel, axisLeft) - dot3(playerVel, axisLeft)) / arc * 180.0f * s;
  if (!std::isfinite(rp) || !std::isfinite(ry)) return false;
  outRp = std::clamp(rp, -360.0f, 360.0f);
  outRy = std::clamp(ry, -360.0f, 360.0f);
  return true;
}

// One-shot diagnostic detector: triggers if sustained horizontal stick input
// (|lookX| > 0.5) produces zero yaw change across 15 consecutive active frames.
struct YawStallDetector {
  int streak = 0;
  bool logged = false;

  bool observe(float lookX, float yawBefore, float yawAfter) {
    if (std::fabs(lookX) <= 0.5f) {
      streak = 0;
      return false;
    }
    if (std::fabs(angle_sub(yawAfter, yawBefore)) >= 1e-4f) {
      streak = 0;
      return false;
    }
    ++streak;
    if (streak >= 15 && !logged) {
      logged = true;
      return true;
    }
    return false;
  }
};

// --- Safe inline button glyph pointer & R_TextWidth helpers
// Embedded Material* pointers travel through C strings, localization filters,
// va() formatting, word-wrap, and button-animation parsers. Keep every pointer
// byte strictly ASCII alphanumeric [0-9A-Z] (never <0x20, space, %, ^, [, ], etc.)
// and 16-byte aligned (low byte 0x50 = 'P').

inline constexpr uint32_t kGlyphX64Marker = 0x50505050u;  // "PPPP" (impossible canonical x64 user high half)
inline constexpr uint8_t kGlyphX64MarkerByte = 0x50u;
inline constexpr uint32_t kGlyphSlotLowByte = 0x50u;      // 'P', 16-byte aligned
inline constexpr char kSafeSlotHighBytes[37] = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ";
inline constexpr int kMaxSafeGlyphSlots = 36;

inline bool is_safe_inline_byte(uint8_t b) {
  return (b >= '0' && b <= '9') || (b >= 'A' && b <= 'Z');
}

inline bool is_safe_inline_ptr32(uint32_t addr) {
  return is_safe_inline_byte(uint8_t(addr & 0xFFu)) &&
         is_safe_inline_byte(uint8_t((addr >> 8) & 0xFFu)) &&
         is_safe_inline_byte(uint8_t((addr >> 16) & 0xFFu)) &&
         is_safe_inline_byte(uint8_t((addr >> 24) & 0xFFu));
}

inline uint32_t safe_glyph_slot_offset(int index) {
  if (index < 0 || index >= kMaxSafeGlyphSlots) return 0;
  return (uint32_t(static_cast<uint8_t>(kSafeSlotHighBytes[index])) << 8) | kGlyphSlotLowByte;
}

// Validates that an inline icon sequence after '^' contains all expected
// non-NUL bytes before advancing `text` in R_TextWidth.
inline bool safe_inline_icon_skip(const char* textAfterCaret, bool iw5, int ptrSize,
                                  int& outSkip, int& outIconWidthByte) {
  outSkip = 0;
  outIconWidthByte = 0;
  if (!textAfterCaret || (textAfterCaret[0] != 1 && textAfterCaret[0] != 2)) return false;
  if (!textAfterCaret[1] || !textAfterCaret[2]) return false;
  int skip = 0;
  if (iw5) {
    if (!textAfterCaret[3]) return false;
    skip = 4 + int(static_cast<uint8_t>(textAfterCaret[3]));
  } else {
    skip = 3 + ptrSize;
  }
  for (int i = 0; i < skip; ++i) {
    if (textAfterCaret[i] == '\0') return false;
  }
  outSkip = skip;
  outIconWidthByte = int(static_cast<signed char>(textAfterCaret[1]));
  return true;
}

inline int compute_inline_icon_px(int iconWidthByte, int fontPixelHeight) {
  int w = (iconWidthByte - 16) * fontPixelHeight + 16;
  return (w + ((w >> 31) & 31)) >> 5;
}

}  // namespace iwpad_look
