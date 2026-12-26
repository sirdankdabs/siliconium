// SPDX-License-Identifier: GPL-3.0-only
// Controller button layouts, stick layouts, stepped-slider helpers, and
// frozen IWPAD_* environment parsers shared across all IW-Pad titles (x86/x64).
// Kept free of Windows API calls so offline unit tests can exercise every path.
#pragma once
#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <optional>

namespace iwpad_layouts {

// Canonical button indices matching IW-Pad's enum Btn (0..15).
constexpr int kBtnA = 0;
constexpr int kBtnB = 1;
constexpr int kBtnX = 2;
constexpr int kBtnY = 3;
constexpr int kBtnLB = 4;
constexpr int kBtnRB = 5;
constexpr int kBtnLT = 6;
constexpr int kBtnRT = 7;
constexpr int kBtnL3 = 8;
constexpr int kBtnR3 = 9;
constexpr int kBtnDUp = 10;
constexpr int kBtnDDown = 11;
constexpr int kBtnDLeft = 12;
constexpr int kBtnDRight = 13;
constexpr int kBtnBack = 14;
constexpr int kBtnStart = 15;
constexpr int kBindableCount = kBtnStart;  // 0..14 (Start is fixed Escape/Pause)

enum class ButtonLayout : int {
  Default = 0,
  Tactical = 1,
  Lefty = 2,
  Flipped = 3,
  TacticalFlipped = 4,
  BumperJumper = 5,
  Count = 6,
};

enum class StickLayout : int {
  Default = 0,
  Southpaw = 1,
  Legacy = 2,
  LegacySouthpaw = 3,
  Count = 4,
};

inline constexpr float kButtonLayoutSteps[int(ButtonLayout::Count)] = {
    0.0f, 1.0f, 2.0f, 3.0f, 4.0f, 5.0f};
inline constexpr const char* kButtonLayoutLabels[int(ButtonLayout::Count)] = {
    "Default", "Tactical", "Lefty", "Flipped", "Tact. Flipped", "Bumper Jump T"};
inline constexpr const char* kButtonLayoutIds[int(ButtonLayout::Count)] = {
    "default", "tactical", "lefty", "flipped", "tactical_flipped", "bumper_jumper"};

inline constexpr float kStickLayoutSteps[int(StickLayout::Count)] = {
    0.0f, 1.0f, 2.0f, 3.0f};
inline constexpr const char* kStickLayoutLabels[int(StickLayout::Count)] = {
    "Default", "Southpaw", "Legacy", "Legacy SP"};
inline constexpr const char* kStickLayoutIds[int(StickLayout::Count)] = {
    "default", "southpaw", "legacy", "legacy_southpaw"};

inline ButtonLayout clamp_button_layout(int v) {
  if (v < 0 || v >= int(ButtonLayout::Count)) return ButtonLayout::Default;
  return static_cast<ButtonLayout>(v);
}

inline ButtonLayout button_layout_from_float(float v) {
  if (!std::isfinite(v)) return ButtonLayout::Default;
  return clamp_button_layout(int(std::lround(v)));
}

inline StickLayout clamp_stick_layout(int v) {
  if (v < 0 || v >= int(StickLayout::Count)) return StickLayout::Default;
  return static_cast<StickLayout>(v);
}

inline StickLayout stick_layout_from_float(float v) {
  if (!std::isfinite(v)) return StickLayout::Default;
  return clamp_stick_layout(int(std::lround(v)));
}

// Self-inverse permutation mapping physical button index (0..14) to the
// canonical Default-layout action index it carries under `layout`.
inline int map_button_slot(ButtonLayout layout, int b) {
  switch (layout) {
    case ButtonLayout::Default:
    case ButtonLayout::Count:
      return b;
    case ButtonLayout::Tactical:
      if (b == kBtnB) return kBtnR3;
      if (b == kBtnR3) return kBtnB;
      return b;
    case ButtonLayout::Lefty:
      if (b == kBtnLT) return kBtnRT;
      if (b == kBtnRT) return kBtnLT;
      if (b == kBtnLB) return kBtnRB;
      if (b == kBtnRB) return kBtnLB;
      return b;
    case ButtonLayout::Flipped:
      if (b == kBtnLT) return kBtnLB;
      if (b == kBtnLB) return kBtnLT;
      if (b == kBtnRT) return kBtnRB;
      if (b == kBtnRB) return kBtnRT;
      return b;
    case ButtonLayout::TacticalFlipped:
      if (b == kBtnB) return kBtnR3;
      if (b == kBtnR3) return kBtnB;
      if (b == kBtnLT) return kBtnLB;
      if (b == kBtnLB) return kBtnLT;
      if (b == kBtnRT) return kBtnRB;
      if (b == kBtnRB) return kBtnRT;
      return b;
    case ButtonLayout::BumperJumper:
      if (b == kBtnA) return kBtnLB;
      if (b == kBtnLB) return kBtnA;
      if (b == kBtnB) return kBtnR3;
      if (b == kBtnR3) return kBtnB;
      return b;
  }
  return b;
}

// Active physical button for each core gameplay action (since map_button_slot
// is an involution, mapping the canonical button returns the physical button).
inline int jump_button(ButtonLayout l) { return map_button_slot(l, kBtnA); }
inline int crouch_button(ButtonLayout l) { return map_button_slot(l, kBtnB); }
inline int reload_button(ButtonLayout l) { return map_button_slot(l, kBtnX); }
inline int tactical_button(ButtonLayout l) { return map_button_slot(l, kBtnLB); }
inline int frag_button(ButtonLayout l) { return map_button_slot(l, kBtnRB); }
inline int ads_button(ButtonLayout l) { return map_button_slot(l, kBtnLT); }
inline int fire_button(ButtonLayout l) { return map_button_slot(l, kBtnRT); }
inline int sprint_button(ButtonLayout l) { return map_button_slot(l, kBtnL3); }
inline int melee_button(ButtonLayout l) { return map_button_slot(l, kBtnR3); }

// Returns the expected command string for physical button `b` under `layout`,
// given the title's Default bind table (15 entries).
inline const char* bind_for(const char* const* baseTable, ButtonLayout layout, int b) {
  if (!baseTable || b < 0 || b >= kBindableCount) return nullptr;
  return baseTable[map_button_slot(layout, b)];
}

inline bool streq_ci(const char* a, const char* b) {
  if (!a || !b) return false;
  while (*a && *b) {
    if (std::tolower(static_cast<unsigned char>(*a)) !=
        std::tolower(static_cast<unsigned char>(*b)))
      return false;
    ++a;
    ++b;
  }
  return *a == '\0' && *b == '\0';
}

// True if `current` is one of IW-Pad's own stock-layout binds for physical
// button `b` (allowing runtime or env layout changes to replace old layout
// binds while never touching custom player rebinds).
inline bool is_managed_bind(const char* const* baseTable, int b, const char* current) {
  if (!baseTable || !current || !*current || b < 0 || b >= kBindableCount) return false;
  for (int li = 0; li < int(ButtonLayout::Count); ++li) {
    const char* cand = bind_for(baseTable, static_cast<ButtonLayout>(li), b);
    if (cand && streq_ci(current, cand)) return true;
  }
  return false;
}

// WaW secondary (vehicle) action expected on physical button `b`, or nullptr.
inline const char* waw_secondary_bind_for(ButtonLayout layout, int b) {
  if (b == fire_button(layout)) return "+gas";
  if (b == ads_button(layout)) return "+reverse";
  if (b == crouch_button(layout)) return "+handbrake";
  return nullptr;
}

inline bool is_managed_waw_secondary(int b, const char* current) {
  if (!current || !*current || b < 0 || b >= kBindableCount) return false;
  for (int li = 0; li < int(ButtonLayout::Count); ++li) {
    const char* cand = waw_secondary_bind_for(static_cast<ButtonLayout>(li), b);
    if (cand && streq_ci(current, cand)) return true;
  }
  return false;
}

// Gameplay stick layout remapping (menus always stay on raw left stick + D-pad).
inline void apply_stick_layout(StickLayout layout, float lx, float ly, float rx, float ry,
                               float& moveX, float& moveY, float& lookX, float& lookY) {
  switch (layout) {
    case StickLayout::Default:
    case StickLayout::Count:
      moveX = lx; moveY = ly; lookX = rx; lookY = ry;
      break;
    case StickLayout::Southpaw:
      moveX = rx; moveY = ry; lookX = lx; lookY = ly;
      break;
    case StickLayout::Legacy:
      moveX = rx; moveY = ly; lookX = lx; lookY = ry;
      break;
    case StickLayout::LegacySouthpaw:
      moveX = lx; moveY = ry; lookX = rx; lookY = ly;
      break;
  }
}

// Stepped slider logic shared by MW2 (nudge = range/40) and MW3 (nudge = step).
// Uses half the minimum step gap as the nudge threshold so small D-pad steps on
// both sensitivity (0.6..4.0) and layout sliders (0..5 / 0..3) advance cleanly
// by one entry while mouse drags snap to the nearest step.
inline int nearest_step_index(const float* steps, int nSteps, float v) {
  if (!steps || nSteps <= 0) return 0;
  int best = 0;
  for (int j = 1; j < nSteps; ++j)
    if (std::fabs(steps[j] - v) < std::fabs(steps[best] - v)) best = j;
  return best;
}

inline float advance_stepped_slider(const float* steps, int nSteps, float v, float last) {
  if (!steps || nSteps <= 0) return v;
  if (!std::isfinite(v)) return std::isfinite(last) ? last : steps[0];
  if (!std::isfinite(last)) last = steps[0];
  float minGap = 1e9f;
  for (int j = 1; j < nSteps; ++j) {
    float g = std::fabs(steps[j] - steps[j - 1]);
    if (g > 1e-4f && g < minGap) minGap = g;
  }
  if (minGap > 1e8f) minGap = 1.0f;
  const float nudgeThresh = minGap * 0.45f;
  int n = nearest_step_index(steps, nSteps, v);
  if (std::fabs(v - last) < nudgeThresh) {
    if (v > last) {
      for (n = nSteps - 1; n > 0 && steps[n - 1] > last + 0.001f; --n) {}
    } else if (v < last) {
      for (n = 0; n < nSteps - 1 && steps[n + 1] < last - 0.001f; ++n) {}
    }
  }
  return steps[n];
}

// --- Frozen IWPAD_* environment variable parsers
// Return std::nullopt when unset, empty, or invalid so archived in-game dvars
// are never clobbered unless the user explicitly sets a valid override.

inline bool normalize_token(const char* raw, char (&out)[64]) {
  if (!raw) return false;
  while (*raw && std::isspace(static_cast<unsigned char>(*raw))) ++raw;
  size_t len = std::strlen(raw);
  while (len > 0 && std::isspace(static_cast<unsigned char>(raw[len - 1]))) --len;
  if (len == 0 || len >= sizeof(out)) return false;
  for (size_t i = 0; i < len; ++i) {
    char c = static_cast<char>(std::tolower(static_cast<unsigned char>(raw[i])));
    out[i] = (c == '-' || c == ' ') ? '_' : c;
  }
  out[len] = '\0';
  return true;
}

inline std::optional<float> parse_float_range(const char* raw, float minVal, float maxVal) {
  char tok[64];
  if (!normalize_token(raw, tok)) return std::nullopt;
  char* end = nullptr;
  float v = std::strtof(tok, &end);
  if (!end || *end != '\0' || !std::isfinite(v)) return std::nullopt;
  if (v < minVal || v > maxVal) return std::nullopt;
  return v;
}

inline std::optional<float> parse_sensitivity(const char* raw) {
  return parse_float_range(raw, 0.1f, 5.0f);
}

inline std::optional<float> parse_deadzone(const char* raw) {
  return parse_float_range(raw, 0.0f, 0.9f);
}

inline std::optional<bool> parse_bool_env(const char* raw) {
  char tok[64];
  if (!normalize_token(raw, tok)) return std::nullopt;
  if (!std::strcmp(tok, "1") || !std::strcmp(tok, "true") ||
      !std::strcmp(tok, "on") || !std::strcmp(tok, "yes"))
    return true;
  if (!std::strcmp(tok, "0") || !std::strcmp(tok, "false") ||
      !std::strcmp(tok, "off") || !std::strcmp(tok, "no"))
    return false;
  return std::nullopt;
}

inline std::optional<ButtonLayout> parse_button_layout(const char* raw) {
  char tok[64];
  if (!normalize_token(raw, tok)) return std::nullopt;
  if (!std::strcmp(tok, "0") || !std::strcmp(tok, "default")) return ButtonLayout::Default;
  if (!std::strcmp(tok, "1") || !std::strcmp(tok, "tactical")) return ButtonLayout::Tactical;
  if (!std::strcmp(tok, "2") || !std::strcmp(tok, "lefty")) return ButtonLayout::Lefty;
  if (!std::strcmp(tok, "3") || !std::strcmp(tok, "flipped")) return ButtonLayout::Flipped;
  if (!std::strcmp(tok, "4") || !std::strcmp(tok, "tactical_flipped"))
    return ButtonLayout::TacticalFlipped;
  if (!std::strcmp(tok, "5") || !std::strcmp(tok, "bumper_jumper"))
    return ButtonLayout::BumperJumper;
  return std::nullopt;
}

inline std::optional<StickLayout> parse_stick_layout(const char* raw) {
  char tok[64];
  if (!normalize_token(raw, tok)) return std::nullopt;
  if (!std::strcmp(tok, "0") || !std::strcmp(tok, "default")) return StickLayout::Default;
  if (!std::strcmp(tok, "1") || !std::strcmp(tok, "southpaw")) return StickLayout::Southpaw;
  if (!std::strcmp(tok, "2") || !std::strcmp(tok, "legacy")) return StickLayout::Legacy;
  if (!std::strcmp(tok, "3") || !std::strcmp(tok, "legacy_southpaw"))
    return StickLayout::LegacySouthpaw;
  return std::nullopt;
}

}  // namespace iwpad_layouts
