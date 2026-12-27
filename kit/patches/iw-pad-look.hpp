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

// Measures a T4 (World at War) string using the engine's original R_TextWidth
// for plain/colored segments and T4's exact DrawText pixel width formula for
// inline "^\x01<w><h><ptr4>" / "^\x02<w><h><ptr4>" controller button glyphs.
// Fast-paths strings without inline icon markers directly to measurePlain.
template <class MeasureFn>
inline int waw_text_width_with_icons(const char* text, int maxChars, int fontPixelHeight,
                                     MeasureFn&& measurePlain) {
  if (!text || !*text) return 0;
  bool hasIcon = false;
  for (const char* p = text; *p; ++p) {
    if (p[0] == '^' && (p[1] == 1 || p[1] == 2)) {
      hasIcon = true;
      break;
    }
  }
  if (!hasIcon) return measurePlain(text, maxChars);

  const int limit = (maxChars > 0) ? maxChars : 0x7fffffff;
  int lineW = 0, maxW = 0, usedChars = 0;
  char chunk[256];
  int chunkLen = 0;

  auto flush = [&]() {
    if (chunkLen <= 0) return;
    chunk[chunkLen] = '\0';
    lineW += measurePlain(chunk, 0);
    if (lineW > maxW) maxW = lineW;
    chunkLen = 0;
  };

  const char* p = text;
  while (*p && usedChars < limit) {
    if (*p == '\r' || *p == '\n') {
      flush();
      lineW = 0;
      ++p;
      continue;
    }
    if (*p == '^' && (p[1] == 1 || p[1] == 2)) {
      int skip = 0, iconW = 0;
      if (!safe_inline_icon_skip(p + 1, /*iw5=*/false, /*ptrSize=*/4, skip, iconW)) {
        flush();
        break;
      }
      flush();
      if (fontPixelHeight > 0) {
        const int px = compute_inline_icon_px(iconW, fontPixelHeight);
        if (px > 0) lineW += px;
      }
      if (lineW > maxW) maxW = lineW;
      p += 1 + skip;
      continue;
    }
    if (*p == '^' && p[1] >= '0' && p[1] <= '9') {
      if (chunkLen + 2 >= int(sizeof(chunk))) flush();
      chunk[chunkLen++] = p[0];
      chunk[chunkLen++] = p[1];
      p += 2;
      continue;
    }
    const unsigned char ch = static_cast<unsigned char>(*p);
    if (chunkLen >= 254 || (chunkLen >= 240 && ch < 0x80u)) flush();
    chunk[chunkLen++] = *p++;
    ++usedChars;
  }
  flush();
  return maxW;
}

// --- Minimal fail-closed x86-32 prologue decoder and R_TextWidth scanner helpers

struct X86Insn {
  size_t len = 0;
  int stackDelta = 0;
  bool setsEbpFrame = false;
  bool dynamicStack = false;
  bool relocatable = false;
  bool isControlFlow = false;
  bool isShortBranch = false;
  int8_t shortRel = 0;
};

inline size_t x86_32_modrm_len(const uint8_t* p, size_t maxLen) {
  if (!p || maxLen < 1) return 0;
  const uint8_t mod = (p[0] >> 6) & 3u;
  const uint8_t rm = p[0] & 7u;
  size_t extra = 1;
  if (mod != 3u && rm == 4u) {
    if (maxLen < 2) return 0;
    const uint8_t sibBase = p[1] & 7u;
    extra += 1;
    if (mod == 0u && sibBase == 5u) extra += 4;
  }
  if (mod == 0u && rm == 5u) extra += 4;
  else if (mod == 1u) extra += 1;
  else if (mod == 2u) extra += 4;
  return (extra <= maxLen) ? extra : 0;
}

// Decodes common MSVC x86-32 prologue/body instructions. Returns len == 0 on
// any unknown or truncated opcode so callers always fail closed.
inline X86Insn decode_x86_32_insn(const uint8_t* code, size_t maxLen) {
  X86Insn out{};
  if (!code || maxLen == 0) return out;
  const uint8_t op = code[0];

  if (op >= 0x50 && op <= 0x57) {
    out.len = 1; out.stackDelta = 4; out.relocatable = true; return out;
  }
  if (op >= 0x58 && op <= 0x5F) {
    out.len = 1; out.stackDelta = -4; out.relocatable = true; return out;
  }
  if (op == 0x90 || (op >= 0x40 && op <= 0x4F)) {
    out.len = 1; out.relocatable = true; return out;
  }
  if (op == 0x66 && maxLen >= 2 && code[1] == 0x90) {
    out.len = 2; out.relocatable = true; return out;
  }
  if (op == 0x6A) {
    if (maxLen < 2) return out;
    out.len = 2; out.stackDelta = 4; out.relocatable = true; return out;
  }
  if (op == 0x68) {
    if (maxLen < 5) return out;
    out.len = 5; out.stackDelta = 4; out.relocatable = true; return out;
  }
  if ((op >= 0xB0 && op <= 0xB7) || op == 0x3C || op == 0x24 || op == 0x0C || op == 0xA8) {
    if (maxLen < 2) return out;
    out.len = 2; out.relocatable = true; return out;
  }
  if ((op >= 0xB8 && op <= 0xBF) || op == 0x3D || op == 0x25 || op == 0x0D ||
      op == 0xA9 || op == 0xA1 || op == 0xA3) {
    if (maxLen < 5) return out;
    out.len = 5; out.relocatable = true; return out;
  }

  auto with_modrm = [&](size_t prefixLen, size_t immLen, bool reloc) -> X86Insn {
    X86Insn r{};
    if (maxLen <= prefixLen) return r;
    const size_t ml = x86_32_modrm_len(code + prefixLen, maxLen - prefixLen);
    if (!ml || prefixLen + ml + immLen > maxLen) return r;
    r.len = prefixLen + ml + immLen;
    r.relocatable = reloc;
    return r;
  };

  if (op == 0x83) {
    out = with_modrm(1, 1, true);
    if (!out.len) return out;
    const int imm = int(static_cast<int8_t>(code[out.len - 1]));
    if (code[1] == 0xEC) out.stackDelta = imm;
    else if (code[1] == 0xC4) out.stackDelta = -imm;
    else if (code[1] == 0xE4) out.dynamicStack = true;
    return out;
  }
  if (op == 0x81) {
    out = with_modrm(1, 4, true);
    if (!out.len) return out;
    int32_t imm = 0;
    for (int i = 0; i < 4; ++i) imm |= int32_t(code[out.len - 4 + i]) << (i * 8);
    if (code[1] == 0xEC) out.stackDelta = imm;
    else if (code[1] == 0xC4) out.stackDelta = -imm;
    else if (code[1] == 0xE4) out.dynamicStack = true;
    return out;
  }
  if (op == 0x80 || op == 0xC6 || op == 0x6B || op == 0xC0 || op == 0xC1) {
    return with_modrm(1, 1, true);
  }
  if (op == 0xC7 || op == 0x69) {
    return with_modrm(1, 4, true);
  }
  if (op == 0xF6 || op == 0xF7) {
    if (maxLen < 2) return out;
    const uint8_t reg = (code[1] >> 3) & 7u;
    const size_t immLen = (reg <= 1u) ? (op == 0xF6 ? 1u : 4u) : 0u;
    return with_modrm(1, immLen, true);
  }
  if ((op <= 0x3B && (op & 7u) <= 3u) ||
      op == 0x84 || op == 0x85 || op == 0x88 || op == 0x89 ||
      op == 0x8A || op == 0x8B || op == 0x8D) {
    out = with_modrm(1, 0, true);
    if (out.len == 2 && ((op == 0x8B && code[1] == 0xEC) || (op == 0x89 && code[1] == 0xE5))) {
      out.setsEbpFrame = true;
    }
    return out;
  }
  if (op == 0x0F && maxLen >= 2) {
    const uint8_t op2 = code[1];
    if (op2 >= 0x80 && op2 <= 0x8F) {
      if (maxLen < 6) return out;
      out.len = 6; out.isControlFlow = true; return out;
    }
    if (op2 == 0xB6 || op2 == 0xB7 || op2 == 0xBE || op2 == 0xBF ||
        op2 == 0xAF || op2 == 0x1F ||
        (op2 >= 0x40 && op2 <= 0x4F) || (op2 >= 0x90 && op2 <= 0x9F)) {
      return with_modrm(2, 0, true);
    }
    return out;
  }
  if ((op >= 0x70 && op <= 0x7F) || op == 0xEB) {
    if (maxLen < 2) return out;
    out.len = 2;
    out.isControlFlow = true;
    out.isShortBranch = true;
    out.shortRel = static_cast<int8_t>(code[1]);
    return out;
  }
  if (op == 0xE8 || op == 0xE9) {
    if (maxLen < 5) return out;
    out.len = 5; out.isControlFlow = true; return out;
  }
  if (op == 0xC3) {
    out.len = 1; out.isControlFlow = true; return out;
  }
  if (op == 0xC2) {
    if (maxLen < 3) return out;
    out.len = 3; out.isControlFlow = true; return out;
  }
  return out;
}

// Returns the stolen prologue byte length (5..14) if the x86-32 function entry
// starts with position-independent non-control-flow instructions and no nearby
// branch jumps back into [0, stolenLen). Returns 0 (fail-closed) otherwise.
inline size_t compute_stolen_prologue_len(const uint8_t* entry, size_t maxBytes) {
  if (!entry || maxBytes < 5) return 0;
  size_t stolen = 0;
  while (stolen < 5) {
    const X86Insn insn = decode_x86_32_insn(entry + stolen, maxBytes - stolen);
    if (insn.len == 0 || !insn.relocatable || insn.isControlFlow) return 0;
    stolen += insn.len;
    if (stolen > 14) return 0;
  }
  // Guard against any nearby backward branch landing inside the overwritten prologue.
  const size_t scanLimit = std::min(maxBytes, size_t(0x38));
  size_t pos = stolen;
  while (pos < scanLimit) {
    const X86Insn insn = decode_x86_32_insn(entry + pos, scanLimit - pos);
    if (insn.len == 0) break;
    if (insn.isShortBranch) {
      const int target = int(pos) + 2 + int(insn.shortRel);
      if (target >= 0 && target < int(stolen)) return 0;
    } else if (insn.len == 6 && entry[pos] == 0x0F && (entry[pos + 1] & 0xF0u) == 0x80u) {
      int32_t rel = 0;
      for (int i = 0; i < 4; ++i) rel |= int32_t(entry[pos + 2 + i]) << (i * 8);
      const int target = int(pos) + 6 + int(rel);
      if (target >= 0 && target < int(stolen)) return 0;
    }
    pos += insn.len;
  }
  return stolen;
}

enum class MaxCharsClampKind { None, StackEsp, StackEbp, RegImm };

// Classifies an occurrence of 0x7FFFFFFF (FF FF FF 7F) at `immOff` inside `code`.
inline MaxCharsClampKind classify_max_chars_clamp(const uint8_t* code, size_t codeLen,
                                                  size_t immOff, size_t& outSiteOff,
                                                  uint8_t& outDisp) {
  outSiteOff = 0;
  outDisp = 0;
  if (!code || immOff + 4 > codeLen) return MaxCharsClampKind::None;
  if (code[immOff] != 0xFF || code[immOff + 1] != 0xFF ||
      code[immOff + 2] != 0xFF || code[immOff + 3] != 0x7F) {
    return MaxCharsClampKind::None;
  }
  // `mov dword ptr [esp+disp8], 0x7FFFFFFF` (C7 44 24 disp8 FF FF FF 7F)
  if (immOff >= 4 && code[immOff - 4] == 0xC7 && code[immOff - 3] == 0x44 && code[immOff - 2] == 0x24) {
    outSiteOff = immOff - 4;
    outDisp = code[immOff - 1];
    return MaxCharsClampKind::StackEsp;
  }
  // `mov dword ptr [ebp+disp8], 0x7FFFFFFF` (C7 45 disp8 FF FF FF 7F)
  if (immOff >= 3 && code[immOff - 3] == 0xC7 && code[immOff - 2] == 0x45) {
    outSiteOff = immOff - 3;
    outDisp = code[immOff - 1];
    return MaxCharsClampKind::StackEbp;
  }
  // `mov reg32, 0x7FFFFFFF` (B8..BF FF FF FF 7F)
  if (immOff >= 1 && code[immOff - 1] >= 0xB8 && code[immOff - 1] <= 0xBF) {
    outSiteOff = immOff - 1;
    outDisp = 0;
    return MaxCharsClampKind::RegImm;
  }
  return MaxCharsClampKind::None;
}

// Backtracks from a 0x7FFFFFFF clamp site to a valid cdecl 3-arg R_TextWidth
// function entry using exact x86-32 instruction decoding and stack-delta tracking.
inline bool find_x86_text_width_entry(const uint8_t* code, size_t codeLen,
                                      size_t siteOff, MaxCharsClampKind kind,
                                      uint8_t disp, size_t& outEntryOff) {
  outEntryOff = 0;
  if (!code || kind == MaxCharsClampKind::None || siteOff >= codeLen) return false;
  if (kind == MaxCharsClampKind::StackEsp && (disp < 0x08 || disp > 0x40 || (disp & 3u) != 0u))
    return false;
  if (kind == MaxCharsClampKind::StackEbp && disp != 0x0C)
    return false;

  const size_t maxBack = std::min(siteOff, size_t(0x34));
  for (size_t back = 4; back <= maxBack; ++back) {
    const size_t entryOff = siteOff - back;
    if (entryOff >= 1) {
      const uint8_t prev = code[entryOff - 1];
      const bool retImmPrev = entryOff >= 3 && code[entryOff - 3] == 0xC2 && code[entryOff - 1] == 0x00;
      if (prev != 0xCC && prev != 0x90 && prev != 0xC3 && !retImmPrev) continue;
    }

    size_t pos = 0;
    int stackDelta = 0;
    bool usesEbp = false;
    bool bad = false;
    bool lastWasForwardJcc = false;
    int lastJccRel = 0;

    while (pos < back) {
      const X86Insn insn = decode_x86_32_insn(code + entryOff + pos, back - pos);
      if (insn.len == 0 || insn.dynamicStack) { bad = true; break; }
      const uint8_t op = code[entryOff + pos];
      if (op == 0xC3 || op == 0xC2 || op == 0xE8 || op == 0xE9 || op == 0xEB) {
        bad = true; break;
      }
      if (insn.isShortBranch) {
        if (insn.shortRel <= 0) { bad = true; break; }
        lastWasForwardJcc = (op == 0x7F || op == 0x7D || op == 0x77);  // jg / jge / ja
        lastJccRel = int(insn.shortRel);
      } else {
        lastWasForwardJcc = false;
        lastJccRel = 0;
      }
      stackDelta += insn.stackDelta;
      if (stackDelta < 0 || stackDelta > 0x80) { bad = true; break; }
      if (insn.setsEbpFrame) usesEbp = true;
      pos += insn.len;
    }
    if (bad || pos != back) continue;

    bool layoutOk = false;
    if (kind == MaxCharsClampKind::StackEsp) {
      layoutOk = (int(disp) == stackDelta + 8);
    } else if (kind == MaxCharsClampKind::StackEbp) {
      layoutOk = usesEbp && (disp == 0x0C);
    } else if (kind == MaxCharsClampKind::RegImm) {
      bool hasCmov = false;
      const size_t afterEnd = std::min(codeLen, siteOff + 15);
      for (size_t k = siteOff + 5; k + 2 <= afterEnd; ++k) {
        if (code[k] == 0x0F && (code[k + 1] == 0x4C || code[k + 1] == 0x4D ||
                                code[k + 1] == 0x4E || code[k + 1] == 0x4F)) {
          hasCmov = true;
          break;
        }
      }
      layoutOk = (lastWasForwardJcc && lastJccRel >= 5 && lastJccRel <= 16) || hasCmov;
    }
    if (!layoutOk) continue;

    if (compute_stolen_prologue_len(code + entryOff, codeLen - entryOff) < 5) continue;
    outEntryOff = entryOff;
    return true;
  }
  return false;
}

// Register-agnostic x86-32 immediate byte comparison (`cmp r8/r32, imm8`).
inline bool has_x86_cmp_imm8(const uint8_t* buf, size_t len, uint8_t imm) {
  if (!buf || len < 2) return false;
  for (size_t i = 0; i < len; ++i) {
    const uint8_t b = buf[i];
    if (b == 0x3C && i + 1 < len && buf[i + 1] == imm) return true;
    if ((b == 0x83 || b == 0x80) && i + 2 < len && buf[i + 1] >= 0xF8 && buf[i + 2] == imm)
      return true;
    if (b == 0x3D && i + 4 < len && buf[i + 1] == imm &&
        buf[i + 2] == 0 && buf[i + 3] == 0 && buf[i + 4] == 0)
      return true;
    if (b == 0x81 && i + 5 < len && buf[i + 1] >= 0xF8 && buf[i + 2] == imm &&
        buf[i + 3] == 0 && buf[i + 4] == 0 && buf[i + 5] == 0)
      return true;
  }
  return false;
}

// Detects an inline icon width calculation `(w - 16) * font->pixelHeight`
// (`sub r32, 0x10` followed shortly by `imul` 0F AF) without falsely rejecting
// unrelated `sub reg, 16` arithmetic.
inline bool has_x86_icon_width_calc(const uint8_t* buf, size_t len) {
  if (!buf || len < 6) return false;
  for (size_t i = 0; i + 3 <= len; ++i) {
    if (buf[i] == 0x83 && buf[i + 1] >= 0xE8 && buf[i + 1] <= 0xEF && buf[i + 2] == 0x10) {
      const size_t end = std::min(len, i + 18);
      for (size_t j = i + 3; j + 2 <= end; ++j) {
        if (buf[j] == 0x0F && buf[j + 1] == 0xAF) return true;
      }
    }
  }
  return false;
}

struct CdeclCallerStats {
  size_t total = 0;
  size_t clean12 = 0;
  size_t clean16 = 0;
  size_t cleanSmall = 0;
  size_t cleanLarge = 0;
};

// Scans up to 28 bytes after an x86-32 `call rel32` for its `add esp, imm8`
// stack cleanup (handling MSVC-scheduled mov/fild/cvtsi2ss/mulss before pop),
// stopping before any subsequent call/jmp/ret.
// Returns the cleanup byte count (4..64) or 0 if not observed.
template <class IsCallFn>
inline uint8_t find_cdecl_call_cleanup(const uint8_t* afterCall, size_t maxLen, IsCallFn&& isCallAt) {
  if (!afterCall || maxLen < 3) return 0;
  const size_t lim = std::min(maxLen, size_t(28));
  for (size_t k = 0; k + 3 <= lim; ++k) {
    const uint8_t b = afterCall[k];
    if (b == 0x83 && afterCall[k + 1] == 0xC4) {
      const uint8_t imm = afterCall[k + 2];
      if (imm >= 4 && imm <= 64 && (imm & 3u) == 0u) return imm;
    }
    if (b == 0xC3 || b == 0xC2 || b == 0xE9) break;
    if (b == 0xE8 && isCallAt(k)) break;
  }
  return 0;
}

inline uint8_t find_cdecl_call_cleanup(const uint8_t* afterCall, size_t maxLen) {
  return find_cdecl_call_cleanup(afterCall, maxLen, [](size_t) { return true; });
}

inline void record_cdecl_cleanup(CdeclCallerStats& st, uint8_t imm) {
  ++st.total;
  if (imm == 0x0C) ++st.clean12;
  else if (imm == 0x10) ++st.clean16;
  else if (imm == 0x04 || imm == 0x08) ++st.cleanSmall;
  else if (imm >= 0x14) ++st.cleanLarge;
}

// Fail-closed 3-arg cdecl caller gate: proves R_TextWidth(text, maxChars, font)
// and rejects R_ConsoleTextWidth (5-6 args), 4-arg T5 variants, and usercall.
inline bool is_verified_cdecl3_callers(const CdeclCallerStats& st) {
  if (st.cleanSmall > 0) return false;
  if (st.clean12 >= 2 && st.clean12 > st.clean16) return true;
  if (st.clean12 >= 1 && st.clean16 == 0 && st.cleanLarge == 0) return true;
  return false;
}

}  // namespace iwpad_look
