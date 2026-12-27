// Offline tests for IW-Pad universal bind guard, direct dispatch, layouts,
// frozen IWPAD_* env parsers, hardened look/yaw math, inline glyph pointer
// safety, and controller rumble state machine.
#include <cassert>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <limits>
#include <string>
#include <vector>
#include "../kit/patches/iw-pad-universal-binds.hpp"
#include "../kit/patches/iw-pad-layouts.hpp"
#include "../kit/patches/iw-pad-look.hpp"
#include "../kit/patches/iw-pad-rumble.hpp"

using namespace iwpad_binds;

static constexpr int kButtons = 15;
static const char* const kNames[kButtons] = {
    "BUTTON_A", "BUTTON_B", "BUTTON_X", "BUTTON_Y", "BUTTON_LSHLDR",
    "BUTTON_RSHLDR", "BUTTON_LTRIG", "BUTTON_RTRIG", "BUTTON_LSTICK",
    "BUTTON_RSTICK", "DPAD_UP", "DPAD_DOWN", "DPAD_LEFT", "DPAD_RIGHT",
    "BUTTON_BACK"};
static const char* const kDefaults[kButtons] = {
    "+gostand", "+stance", "+usereload", "weapnext", "+smoke",
    "+frag", "+speed_throw", "+attack", "+breath_sprint", "+melee",
    "+actionslot 1", "+actionslot 2", "+actionslot 3", "+actionslot 4", "+scores"};

static void test_bind_guard() {
  BindGuard guard;
  const char* profile[kButtons]{};
  std::vector<std::string> queue;
  int restoreLogs = 0, lastMissing = 0, verifiedLogs = 0;

  auto run = [&](uint32_t now, bool enabled, bool reconnected) {
    return guard.check(
        now, enabled, reconnected, kButtons,
        [&](int b) { return profile[b]; },
        [](int b) { return kNames[b]; },
        [](int b) { return kDefaults[b]; },
        [&](const char* cmd) { queue.emplace_back(cmd); },
        [&](int m) { ++restoreLogs; lastMissing = m; },
        [&]() { ++verifiedLogs; });
  };

  // Disabled -> does nothing.
  assert(run(0, false, false) == 0);
  assert(queue.empty() && restoreLogs == 0 && verifiedLogs == 0);

  // First enable with custom bind on A (0) and empty string on RT (7) -> restores 14 buttons.
  profile[0] = "+custom_jump";
  profile[7] = "";
  assert(run(10, true, false) == 14);
  assert(queue.size() == 14 && restoreLogs == 1 && lastMissing == 14 && !guard.verified);
  for (const auto& cmd : queue) {
    assert(cmd.find("bind BUTTON_A ") == std::string::npos);
  }
  assert(guard.interval == 250u);

  // Backoff while engine ignores binds (e.g. during loading): 250 -> 500 -> 1000 -> 2000 -> 4000 -> 4000.
  queue.clear();
  assert(run(200, true, false) == 0);  // inside 250 ms
  assert(queue.empty());
  assert(run(260, true, false) == 14);
  assert(guard.interval == 500u && restoreLogs == 1);  // throttled log
  assert(run(760, true, false) == 14);
  assert(guard.interval == 1000u);
  assert(run(1760, true, false) == 14);
  assert(guard.interval == 2000u);
  assert(run(3760, true, false) == 14);
  assert(guard.interval == 4000u);
  assert(run(7760, true, false) == 14);
  assert(guard.interval == 4000u);

  // Engine applies all binds -> verified on next check, steady 500 ms cadence.
  queue.clear();
  for (int i = 1; i < kButtons; ++i) profile[i] = kDefaults[i];
  assert(run(11760, true, false) == 0);
  assert(queue.empty() && guard.verified && verifiedLogs == 1 && guard.interval == 500u);
  assert(strcmp(profile[0], "+custom_jump") == 0);

  // Mid-session partial wipe (e.g. profile reload / config.cfg unbindall) repairs only missing keys.
  profile[2] = nullptr;
  profile[6] = "";
  assert(run(12000, true, false) == 0);  // inside 500 ms steady check
  assert(run(12260, true, false) == 2);
  assert(queue.size() == 2 && !guard.verified && restoreLogs == 2 && lastMissing == 2);
  assert(queue[0] == "bind BUTTON_X \"+usereload\"\n");
  assert(queue[1] == "bind BUTTON_LTRIG \"+speed_throw\"\n");
  assert(guard.interval == 250u);

  // Immediate re-check on controller reconnect / backend switch bypasses backoff interval.
  queue.clear();
  profile[2] = kDefaults[2];
  profile[6] = kDefaults[6];
  assert(run(12270, true, true) == 0);
  assert(guard.verified && verifiedLogs == 2 && guard.interval == 500u);

  // Immediate re-check after disable -> enable transition.
  profile[9] = nullptr;
  assert(run(12275, false, false) == 0);
  assert(run(12280, true, false) == 1);
  assert(queue.size() == 1 && queue[0] == "bind BUTTON_RSTICK \"+melee\"\n");
}

static void test_direct_buttons() {
  DirectButtons<kButtons> direct;
  const char* profile[kButtons]{};
  std::vector<std::string> queue;

  auto padKey = [](int b) { return b + 1; };
  auto bindingOf = [&](int k) -> const char* { return (k >= 1 && k <= kButtons) ? profile[k - 1] : nullptr; };
  auto defaultBind = [](int b) { return kDefaults[b]; };
  auto cbuf = [&](const char* cmd) { queue.emplace_back(cmd); };

  // Bound button -> returns false (engine handles normally).
  profile[0] = "+gostand";
  assert(!direct.dispatch(0, padKey(0), true, 100, padKey, bindingOf, defaultBind, cbuf));
  assert(queue.empty());

  // Menu key (key != padKey(b)) and out-of-range START -> returns false.
  assert(!direct.dispatch(1, 27, true, 100, padKey, bindingOf, defaultBind, cbuf));
  assert(!direct.dispatch(kButtons, 27, true, 100, padKey, bindingOf, defaultBind, cbuf));
  assert(queue.empty());

  // Unbound +action pressed -> direct dispatch; bind finishes while held -> release still pairs cleanly!
  assert(direct.dispatch(7, padKey(7), true, 100, padKey, bindingOf, defaultBind, cbuf));
  profile[7] = "+attack";
  assert(direct.dispatch(7, padKey(7), false, 150, padKey, bindingOf, defaultBind, cbuf));
  // Subsequent press now uses normal engine bind.
  assert(!direct.dispatch(7, padKey(7), true, 200, padKey, bindingOf, defaultBind, cbuf));
  assert(!direct.dispatch(7, padKey(7), false, 250, padKey, bindingOf, defaultBind, cbuf));

  // Unbound one-shot command (weapnext, no leading '+') dispatches press only and consumes release silently.
  assert(direct.dispatch(3, padKey(3), true, 300, padKey, bindingOf, defaultBind, cbuf));
  assert(direct.dispatch(3, padKey(3), false, 350, padKey, bindingOf, defaultBind, cbuf));

  assert((queue == std::vector<std::string>{"+attack 8 100\n", "-attack 8 150\n", "weapnext\n"}));
}

static void test_bind_guard_layout_reconciliation() {
  using namespace iwpad_layouts;
  BindGuard guard;
  const char* profile[kButtons]{};
  for (int i = 0; i < kButtons; ++i) profile[i] = kDefaults[i];
  profile[kBtnX] = "+custom_use";  // non-managed custom bind: must NEVER be overwritten!
  std::vector<std::string> queue;

  auto run = [&](uint32_t now, ButtonLayout layout, bool changed) {
    queue.clear();
    return guard.check(
        now, true, changed, kButtons,
        [&](int b) { return profile[b]; },
        [](int b) { return kNames[b]; },
        [layout](int b) { return bind_for(kDefaults, layout, b); },
        [&](const char* cmd) { queue.emplace_back(cmd); },
        [](int) {},
        []() {},
        [](int b, const char* cur) { return is_managed_bind(kDefaults, b, cur); },
        streq_ci);
  };

  // Steady on Default -> 0 updates.
  assert(run(100, ButtonLayout::Default, false) == 0);
  assert(queue.empty());

  // Switch to Tactical -> updates ONLY B (+melee) and R3 (+stance); keeps +custom_use!
  assert(run(110, ButtonLayout::Tactical, true) == 2);
  assert(queue.size() == 2);
  assert(queue[0] == "bind BUTTON_B \"+melee\"\n");
  assert(queue[1] == "bind BUTTON_RSTICK \"+stance\"\n");
  profile[kBtnB] = "+melee";
  profile[kBtnR3] = "+stance";
  assert(run(400, ButtonLayout::Tactical, false) == 0);
  assert(std::strcmp(profile[kBtnX], "+custom_use") == 0);

  // Switch to Tactical Flipped -> updates LT/RT/LB/RB (B and R3 already match Tactical!).
  assert(run(410, ButtonLayout::TacticalFlipped, true) == 4);
  assert(queue.size() == 4);
  assert(queue[0] == "bind BUTTON_LSHLDR \"+speed_throw\"\n");
  assert(queue[1] == "bind BUTTON_RSHLDR \"+attack\"\n");
  assert(queue[2] == "bind BUTTON_LTRIG \"+smoke\"\n");
  assert(queue[3] == "bind BUTTON_RTRIG \"+frag\"\n");
  assert(std::strcmp(profile[kBtnX], "+custom_use") == 0);

  // Switch from Default to Bumper Jumper Tactical -> updates A, LB, B, R3 while preserving +custom_use!
  for (int i = 0; i < kButtons; ++i) profile[i] = kDefaults[i];
  profile[kBtnX] = "+custom_use";
  assert(run(500, ButtonLayout::BumperJumper, true) == 4);
  assert(queue.size() == 4);
  assert(queue[0] == "bind BUTTON_A \"+smoke\"\n");
  assert(queue[1] == "bind BUTTON_B \"+melee\"\n");
  assert(queue[2] == "bind BUTTON_LSHLDR \"+gostand\"\n");
  assert(queue[3] == "bind BUTTON_RSTICK \"+stance\"\n");
  assert(std::strcmp(profile[kBtnX], "+custom_use") == 0);
}

static void test_layouts_and_env_parsers() {
  using namespace iwpad_layouts;
  // Every button layout must be a bijection over 0..14 and an involution.
  for (int li = 0; li < int(ButtonLayout::Count); ++li) {
    auto l = static_cast<ButtonLayout>(li);
    bool seen[kBindableCount]{};
    for (int b = 0; b < kBindableCount; ++b) {
      int mapped = map_button_slot(l, b);
      assert(mapped >= 0 && mapped < kBindableCount && !seen[mapped]);
      seen[mapped] = true;
      assert(map_button_slot(l, mapped) == b);
    }
  }
  assert(fire_button(ButtonLayout::Default) == kBtnRT && ads_button(ButtonLayout::Default) == kBtnLT);
  assert(melee_button(ButtonLayout::Tactical) == kBtnB && crouch_button(ButtonLayout::Tactical) == kBtnR3);
  assert(fire_button(ButtonLayout::Lefty) == kBtnLT && ads_button(ButtonLayout::Lefty) == kBtnRT);
  assert(fire_button(ButtonLayout::Flipped) == kBtnRB && ads_button(ButtonLayout::Flipped) == kBtnLB);
  assert(fire_button(ButtonLayout::TacticalFlipped) == kBtnRB && crouch_button(ButtonLayout::TacticalFlipped) == kBtnR3);
  assert(jump_button(ButtonLayout::BumperJumper) == kBtnLB &&
         tactical_button(ButtonLayout::BumperJumper) == kBtnA &&
         crouch_button(ButtonLayout::BumperJumper) == kBtnR3 &&
         melee_button(ButtonLayout::BumperJumper) == kBtnB);

  // All 4 stick layouts.
  float mx, my, lx, ly;
  apply_stick_layout(StickLayout::Default, 0.1f, 0.2f, 0.3f, 0.4f, mx, my, lx, ly);
  assert(mx == 0.1f && my == 0.2f && lx == 0.3f && ly == 0.4f);
  apply_stick_layout(StickLayout::Southpaw, 0.1f, 0.2f, 0.3f, 0.4f, mx, my, lx, ly);
  assert(mx == 0.3f && my == 0.4f && lx == 0.1f && ly == 0.2f);
  apply_stick_layout(StickLayout::Legacy, 0.1f, 0.2f, 0.3f, 0.4f, mx, my, lx, ly);
  assert(mx == 0.3f && my == 0.2f && lx == 0.1f && ly == 0.4f);
  apply_stick_layout(StickLayout::LegacySouthpaw, 0.1f, 0.2f, 0.3f, 0.4f, mx, my, lx, ly);
  assert(mx == 0.1f && my == 0.4f && lx == 0.3f && ly == 0.2f);

  // Stepped slider: MW2 (range/40 = 0.125 on 0..5!) and MW3 (0.01) both step cleanly 0->1->...->5 and back.
  float cur = 0.0f;
  for (int i = 1; i < int(ButtonLayout::Count); ++i) {
    float next = advance_stepped_slider(kButtonLayoutSteps, int(ButtonLayout::Count), cur + 0.125f, cur);
    assert(next == float(i));
    cur = next;
  }
  for (int i = int(ButtonLayout::Count) - 2; i >= 0; --i) {
    float next = advance_stepped_slider(kButtonLayoutSteps, int(ButtonLayout::Count), cur - 0.125f, cur);
    assert(next == float(i));
    cur = next;
  }
  // Mouse drag snaps to nearest step.
  assert(advance_stepped_slider(kButtonLayoutSteps, int(ButtonLayout::Count), 3.7f, 0.0f) == 4.0f);
  // Console sensitivity steps (MW2 nudge = (4.0-0.6)/40 = 0.085 < 0.09).
  constexpr float kSens[] = {0.6f, 1.0f, 1.4f, 1.8f, 2.0f, 2.2f, 2.6f, 3.0f, 3.5f, 4.0f};
  assert(advance_stepped_slider(kSens, 10, 1.8f + 0.085f, 1.8f) == 2.0f);
  assert(advance_stepped_slider(kSens, 10, 2.0f - 0.085f, 2.0f) == 1.8f);

  // Frozen 6-var IWPAD_* env parsers.
  assert(!parse_sensitivity(nullptr) && !parse_sensitivity("") && !parse_sensitivity("0.05") &&
         !parse_sensitivity("5.5") && !parse_sensitivity("nan") && !parse_sensitivity("abc"));
  assert(std::fabs(*parse_sensitivity("2.6") - 2.6f) < 1e-5f);
  assert(std::fabs(*parse_sensitivity(" 0.1 ") - 0.1f) < 1e-5f);
  assert(!parse_deadzone(nullptr) && !parse_deadzone("-0.1") && !parse_deadzone("0.95"));
  assert(std::fabs(*parse_deadzone("0.15") - 0.15f) < 1e-5f);
  assert(!parse_bool_env(nullptr) && !parse_bool_env("") && !parse_bool_env("maybe"));
  assert(*parse_bool_env("1") == true && *parse_bool_env("TRUE") == true && *parse_bool_env("on") == true);
  assert(*parse_bool_env("0") == false && *parse_bool_env("False") == false && *parse_bool_env("off") == false);
  assert(*parse_button_layout("default") == ButtonLayout::Default);
  assert(*parse_button_layout("Tactical") == ButtonLayout::Tactical);
  assert(*parse_button_layout("lefty") == ButtonLayout::Lefty);
  assert(*parse_button_layout("flipped") == ButtonLayout::Flipped);
  assert(*parse_button_layout("tactical_flipped") == ButtonLayout::TacticalFlipped);
  assert(*parse_button_layout("tactical-flipped") == ButtonLayout::TacticalFlipped);
  assert(*parse_button_layout("bumper_jumper") == ButtonLayout::BumperJumper);
  assert(*parse_button_layout("5") == ButtonLayout::BumperJumper);
  assert(!parse_button_layout("6") && !parse_button_layout("invalid"));
  assert(*parse_stick_layout("default") == StickLayout::Default);
  assert(*parse_stick_layout("southpaw") == StickLayout::Southpaw);
  assert(*parse_stick_layout("legacy") == StickLayout::Legacy);
  assert(*parse_stick_layout("legacy_southpaw") == StickLayout::LegacySouthpaw);
  assert(*parse_stick_layout("legacy-southpaw") == StickLayout::LegacySouthpaw);
  assert(*parse_stick_layout("3") == StickLayout::LegacySouthpaw);
  assert(!parse_stick_layout("4") && !parse_stick_layout(""));
}

static void test_look_math_and_yaw_guards() {
  using namespace iwpad_look;
  const float kNaN = std::numeric_limits<float>::quiet_NaN();
  const float kInf = std::numeric_limits<float>::infinity();

  // 1. Reproduce WaW/MW2 asymmetric NaN yawDelta latch: yd=NaN while pd=0.
  //    Hardened compute_look_step MUST recover yd and apply horizontal yaw immediately!
  LookStepParams lp{};
  lp.stickX = 1.0f;
  lp.stickY = 0.0f;
  lp.dt = 1.0f / 60.0f;
  float pd = 0.0f, yd = kNaN, pitch = 0.0f, yaw = 10.0f;
  auto res = compute_look_step(lp, pd, yd, pitch, yaw);
  assert(res.recoveredState);
  assert(std::isfinite(yd) && yd > 0.0f);
  assert(std::isfinite(yaw) && yaw < 10.0f);  // right stick turns right (yaw decreases)

  // 2. Float32 ULP precision collapse guard on huge unclamped viewYaw (1e8).
  yaw = 1e8f;
  float yawBefore = yaw;
  res = compute_look_step(lp, pd, yd, pitch, yaw);
  assert(std::isfinite(yaw) && std::fabs(yaw) < 360.0f && yaw != yawBefore);

  // 3. Zero/negative/NaN yaw dvars & fovScale fall back cleanly so yaw never dies.
  lp.rateYaw = 0.0f;
  lp.rateYawAds = kNaN;
  lp.fovScale = 0.0f;
  lp.accelLerp = -50.0f;
  lp.adsLerp = kNaN;
  yaw = 90.0f;
  yd = 0.0f;
  res = compute_look_step(lp, pd, yd, pitch, yaw);
  assert(res.effRateYaw >= 250.0f && yaw < 90.0f);

  // 4. SCALE_VIEW_AXIS with graphScale > 1.0 never inverts or zeroes minor axis.
  lp = LookStepParams{};
  lp.stickX = 0.4f;
  lp.stickY = 1.0f;
  lp.graphScale = 1.5f;
  lp.dt = 1.0f / 60.0f;
  yaw = 45.0f;
  pd = yd = 0.0f;
  res = compute_look_step(lp, pd, yd, pitch, yaw);
  assert(res.deltaYaw <= 0.0f && std::isfinite(yaw));

  // 5. Bounded diff_track_angle never loops on huge/NaN angles and crosses 355->5 shortest way.
  assert(std::isfinite(diff_track_angle(1e12f, -1e12f, 40.0f, 0.016f)));
  assert(diff_track_angle(kNaN, 10.0f, 40.0f, 0.016f) == 0.0f);
  float tracked = diff_track_angle(5.0f, 355.0f, 10.0f, 0.05f);
  assert(tracked > 355.0f || tracked <= 5.0f);

  // 6. Lock-on rates: tiny melee-range distSqr and NaN velocity never explode horizontal yaw.
  const float axisUp[3] = {0.0f, 0.0f, 1.0f};
  const float axisLeft[3] = {0.0f, 1.0f, 0.0f};
  const float pVel[3] = {0.0f, 0.0f, 0.0f};
  const float tVel[3] = {0.0f, 300.0f, 0.0f};
  float rp = 0.0f, ry = 0.0f;
  assert(compute_lockon_rates(1e-12f, tVel, pVel, axisUp, axisLeft, 0.6f, rp, ry));
  assert(std::isfinite(rp) && std::isfinite(ry) && std::fabs(ry) <= 360.0f);
  const float nanVel[3] = {0.0f, kNaN, 0.0f};
  assert(!compute_lockon_rates(10000.0f, nanVel, pVel, axisUp, axisLeft, 0.6f, rp, ry));
  assert(!compute_lockon_rates(kNaN, tVel, pVel, axisUp, axisLeft, 0.6f, rp, ry));
  assert(!compute_lockon_rates(kInf, tVel, pVel, axisUp, axisLeft, 0.6f, rp, ry));

  // 7. YawStallDetector fires once on 15 stalled frames and resets on normal motion.
  YawStallDetector det;
  for (int i = 0; i < 14; ++i) assert(!det.observe(0.8f, 45.0f, 45.0f));
  assert(!det.observe(0.8f, 45.0f, 44.5f));  // moved -> resets streak!
  for (int i = 0; i < 14; ++i) assert(!det.observe(0.8f, 44.5f, 44.5f));
  assert(det.observe(0.8f, 44.5f, 44.5f));   // 15th consecutive stall -> fires!
  assert(!det.observe(0.8f, 44.5f, 44.5f));  // one-shot!
}

static void test_glyph_pointer_and_text_width_safety() {
  using namespace iwpad_look;
  // All 34 button/dpad slots at every candidate base must be pure [0-9A-Z], 16-byte aligned, non-overlapping.
  for (uint32_t base : {0x41410000u, 0x57570000u, 0x31310000u, 0x39390000u}) {
    uint32_t prevOff = 0;
    for (int i = 0; i < 34; ++i) {
      uint32_t off = safe_glyph_slot_offset(i);
      assert((off & 0xFu) == 0u);  // 16-byte aligned
      assert(off + 0x100u <= 0x10000u);
      if (i > 0) assert(off >= prevOff + 0x100u);
      prevOff = off;
      assert(is_safe_inline_ptr32(base + off));
    }
  }
  assert(is_safe_inline_ptr32(kGlyphX64Marker));

  // safe_inline_icon_skip: accepts full IW4 x86/x64 and IW5 named icons, rejects truncated strings.
  int skip = 0, iconW = 0;
  const char iw4x86[] = "\x01\x33\x33P2AA";
  assert(safe_inline_icon_skip(iw4x86, false, 4, skip, iconW) && skip == 7 && iconW == 0x33);
  assert(compute_inline_icon_px(iconW, 48) == 53);
  const char iw4x64[] = "\x01\x33\x33P2AAPPPP";
  assert(safe_inline_icon_skip(iw4x64, false, 8, skip, iconW) && skip == 11 && iconW == 0x33);
  const char iw5[] = "\x01\x33\x33\x07iwpad02";
  assert(safe_inline_icon_skip(iw5, true, 8, skip, iconW) && skip == 11 && iconW == 0x33);
  const char trunc[] = "\x01\x33\x33P2";
  assert(!safe_inline_icon_skip(trunc, false, 4, skip, iconW));
  assert(!safe_inline_icon_skip(trunc, false, 8, skip, iconW));
}

static void test_waw_text_width_with_icons() {
  using namespace iwpad_look;
  // Mock native R_TextWidth: skips ^0..^9 color codes, treats each visible char as 10 px,
  // handles \r/\n multiline max, and honors maxChars (<= 0 means unlimited).
  int calls = 0;
  std::vector<std::string> seenChunks;
  auto mockNative = [&](const char* s, int maxChars) -> int {
    ++calls;
    seenChunks.emplace_back(s ? s : "");
    if (!s) return 0;
    const int lim = (maxChars > 0) ? maxChars : 0x7fffffff;
    int lineW = 0, maxW = 0, n = 0;
    for (const char* p = s; *p && n < lim;) {
      if (*p == '\r' || *p == '\n') { lineW = 0; ++p; continue; }
      if (*p == '^' && p[1] >= '0' && p[1] <= '9') { p += 2; continue; }
      lineW += 10;
      if (lineW > maxW) maxW = lineW;
      ++n;
      ++p;
    }
    return maxW;
  };

  // 1. Plain string fast-path: passed directly to native R_TextWidth in 1 call.
  calls = 0; seenChunks.clear();
  assert(waw_text_width_with_icons("Press ^3F^7 to use", 0, 48, mockNative) == 140);
  assert(calls == 1 && seenChunks[0] == "Press ^3F^7 to use");

  // 2. Realistic WaW weapon pickup hint with inline X button icon (w=0x33, pixelHeight=48 -> 53 px).
  calls = 0; seenChunks.clear();
  const char* pickup = "Hold ^7^\x01\x33\x33P2AA to swap for M1 Garand";
  const int wFixed = waw_text_width_with_icons(pickup, 0, 48, mockNative);
  for (const auto& ch : seenChunks) {
    assert(ch.find("^\x01") == std::string::npos);
    assert(ch.find("P2AA") == std::string::npos);
  }
  const int wStock = mockNative(pickup, 0);  // unpatched: counts ^\x0133P2AA as 8 chars (80 px)
  // "Hold " (50) + icon (53) + " to swap for M1 Garand" (220) = 323 px
  assert(wFixed == 50 + 53 + 220);
  assert(wStock == 50 + 80 + 220);  // stock over-measures by 27 px here (more on wider fonts)
  assert(wFixed < wStock);

  // 3. Multiple icons (^\x01 and ^\x02) + color codes + multiline max.
  const char* multi = "Short\n^3Hold ^7^\x01\x33\x33P2AA^7 + ^7^\x02\x38\x2eP4AA^7!\r\nEnd";
  // Line 1: 50; Line 2: "Hold "(50) + 53 + " + "(30) + compute(0x38,48)=60 + "!"(10) = 203; Line 3: 30
  assert(compute_inline_icon_px(0x38, 48) == 60);
  assert(waw_text_width_with_icons(multi, 0, 48, mockNative) == 203);

  // 4. Truncated inline icon must fail-safe without over-reading past NUL.
  assert(waw_text_width_with_icons("Hold ^7^\x01\x33\x33P2", 0, 48, mockNative) == 50);

  // 5. maxChars truncation: 5 stops before icon; 8 includes icon + 3 visible chars (" to").
  assert(waw_text_width_with_icons(pickup, 5, 48, mockNative) == 50);
  assert(waw_text_width_with_icons(pickup, 8, 48, mockNative) == 50 + 53 + 30);
}

static void test_x86_prologue_and_waw_text_width_scanner() {
  using namespace iwpad_look;

  // 1. Standard 3-arg cdecl stack-clamp (iw5sp 0x5b9900 layout).
  {
    const uint8_t fn[] = {
      0xCC,
      0x51, 0x53, 0x55,                    // push ecx; push ebx; push ebp (delta=12)
      0x33, 0xED, 0x33, 0xDB,              // xor ebp, ebp; xor ebx, ebx
      0x39, 0x6C, 0x24, 0x14,              // cmp [esp+0x14], ebp
      0x7F, 0x08,                          // jg +8
      0xC7, 0x44, 0x24, 0x14, 0xFF, 0xFF, 0xFF, 0x7F,  // mov [esp+0x14], 0x7FFFFFFF (imm at 18)
      0x83, 0xF8, 0x0D, 0x74, 0x05,        // cmp eax, 0x0d; je +5
      0x83, 0xF8, 0x0A, 0x74, 0x05,        // cmp eax, 0x0a; je +5
      0x83, 0xF8, 0x5E, 0x75, 0x05,        // cmp eax, 0x5e; jne +5
      0x80, 0xF9, 0x30, 0xC3               // cmp cl, '0'; ret
    };
    size_t site = 0, entry = 0;
    uint8_t disp = 0;
    auto kind = classify_max_chars_clamp(fn, sizeof(fn), 18, site, disp);
    assert(kind == MaxCharsClampKind::StackEsp && site == 14 && disp == 0x14);
    assert(find_x86_text_width_entry(fn, sizeof(fn), site, kind, disp, entry) && entry == 1);
    assert(compute_stolen_prologue_len(fn + entry, sizeof(fn) - entry) == 5);
    assert(has_x86_cmp_imm8(fn + site, sizeof(fn) - site, 0x0D));
    assert(has_x86_cmp_imm8(fn + site, sizeof(fn) - site, 0x0A));
    assert(has_x86_cmp_imm8(fn + site, sizeof(fn) - site, 0x5E));
    assert(has_x86_cmp_imm8(fn + site, sizeof(fn) - site, 0x30));
    assert(!has_x86_icon_width_calc(fn + site, sizeof(fn) - site));
  }

  // 2. Interleaved-push stack-clamp (iw5sp 0x5b99b0 layout: mov/xor/cmp BEFORE push esi; push edi).
  {
    const uint8_t fn[] = {
      0xCC,
      0x83, 0xEC, 0x08,                    // sub esp, 8 (delta=8)
      0x53, 0x55,                          // push ebx; push ebp (delta=16)
      0x8B, 0x6C, 0x24, 0x14,              // mov ebp, [esp+0x14]
      0x33, 0xDB,                          // xor ebx, ebx
      0x39, 0x5C, 0x24, 0x18,              // cmp [esp+0x18], ebx
      0x56, 0x57,                          // push esi; push edi (delta=24)
      0x89, 0x5C, 0x24, 0x1C,              // mov [esp+0x1c], ebx
      0x7F, 0x08,                          // jg +8
      0xC7, 0x44, 0x24, 0x20, 0xFF, 0xFF, 0xFF, 0x7F,  // mov [esp+0x20], 0x7FFFFFFF (imm at 28)
      0x83, 0xFF, 0x0D, 0xC3               // cmp edi, 0x0d; ret
    };
    size_t site = 0, entry = 0;
    uint8_t disp = 0;
    auto kind = classify_max_chars_clamp(fn, sizeof(fn), 28, site, disp);
    assert(kind == MaxCharsClampKind::StackEsp && site == 24 && disp == 0x20);
    assert(find_x86_text_width_entry(fn, sizeof(fn), site, kind, disp, entry) && entry == 1);
    assert(compute_stolen_prologue_len(fn + entry, sizeof(fn) - entry) == 5);
    assert(has_x86_cmp_imm8(fn + site, sizeof(fn) - site, 0x0D));  // register-agnostic cmp edi, 0x0d
  }

  // 3. EBP-frame 3-arg cdecl stack-clamp (`push ebp; mov ebp, esp; ... mov [ebp+0x0c], 0x7FFFFFFF`).
  {
    const uint8_t fn[] = {
      0x90,
      0x55, 0x8B, 0xEC, 0x83, 0xEC, 0x08,  // push ebp; mov ebp, esp; sub esp, 8 (stolen=6)
      0x53, 0x56,                          // push ebx; push esi
      0x83, 0x7D, 0x0C, 0x00,              // cmp dword [ebp+0x0c], 0
      0x7F, 0x07,                          // jg +7
      0xC7, 0x45, 0x0C, 0xFF, 0xFF, 0xFF, 0x7F,  // mov [ebp+0x0c], 0x7FFFFFFF (imm at 18)
      0xC3
    };
    size_t site = 0, entry = 0;
    uint8_t disp = 0;
    auto kind = classify_max_chars_clamp(fn, sizeof(fn), 18, site, disp);
    assert(kind == MaxCharsClampKind::StackEbp && site == 15 && disp == 0x0C);
    assert(find_x86_text_width_entry(fn, sizeof(fn), site, kind, disp, entry) && entry == 1);
    assert(compute_stolen_prologue_len(fn + entry, sizeof(fn) - entry) == 6);
  }

  // 4. Register-held maxChars (`mov esi, 0x7FFFFFFF` after `jg +5` and with `cmovle`).
  {
    const uint8_t fnJg[] = {
      0xCC,
      0x53, 0x56, 0x57,                    // push ebx; push esi; push edi
      0x8B, 0x74, 0x24, 0x14,              // mov esi, [esp+0x14] (stolen=7)
      0x85, 0xF6,                          // test esi, esi
      0x7F, 0x05,                          // jg +5
      0xBE, 0xFF, 0xFF, 0xFF, 0x7F,        // mov esi, 0x7FFFFFFF (imm at 13)
      0xC3
    };
    size_t site = 0, entry = 0;
    uint8_t disp = 0;
    auto kind = classify_max_chars_clamp(fnJg, sizeof(fnJg), 13, site, disp);
    assert(kind == MaxCharsClampKind::RegImm && site == 12);
    assert(find_x86_text_width_entry(fnJg, sizeof(fnJg), site, kind, disp, entry) && entry == 1);
    assert(compute_stolen_prologue_len(fnJg + entry, sizeof(fnJg) - entry) == 7);

    const uint8_t fnCmov[] = {
      0xC3,
      0x53, 0x56,                          // push ebx; push esi
      0x8B, 0x74, 0x24, 0x10,              // mov esi, [esp+0x10] (stolen=6)
      0x85, 0xF6,                          // test esi, esi
      0xB8, 0xFF, 0xFF, 0xFF, 0x7F,        // mov eax, 0x7FFFFFFF (imm at 10)
      0x0F, 0x4E, 0xF0,                    // cmovle esi, eax
      0xC3
    };
    kind = classify_max_chars_clamp(fnCmov, sizeof(fnCmov), 10, site, disp);
    assert(kind == MaxCharsClampKind::RegImm && site == 9);
    assert(find_x86_text_width_entry(fnCmov, sizeof(fnCmov), site, kind, disp, entry) && entry == 1);
    assert(compute_stolen_prologue_len(fnCmov + entry, sizeof(fnCmov) - entry) == 6);
  }

  // 5. 4-arg BlackOps R_TextWidth (0x6b9a10 verbatim) MUST be rejected by 3-arg disp check!
  {
    const uint8_t bo1[] = {
      0xCC,
      0x83, 0xEC, 0x0C, 0x55, 0x57,        // sub esp, 0xc; push ebp; push edi (delta=20)
      0x33, 0xED, 0x33, 0xFF,
      0x39, 0x6C, 0x24, 0x20,              // arg2 at delta+12 (0x20), NOT delta+8 (0x1c)!
      0x7F, 0x08,
      0xC7, 0x44, 0x24, 0x20, 0xFF, 0xFF, 0xFF, 0x7F,  // imm at 20
      0xC3
    };
    size_t site = 0, entry = 0;
    uint8_t disp = 0;
    auto kind = classify_max_chars_clamp(bo1, sizeof(bo1), 20, site, disp);
    assert(kind == MaxCharsClampKind::StackEsp && disp == 0x20);
    assert(!find_x86_text_width_entry(bo1, sizeof(bo1), site, kind, disp, entry));
  }

  // 6. Fail-closed trampoline safety: reject branches inside stolen bytes, backward jumps into
  //    stolen bytes, and unknown opcodes.
  {
    const uint8_t branchInStolen[] = { 0x85, 0xC0, 0x74, 0x05, 0x53, 0x56, 0x57, 0xC3 };
    assert(compute_stolen_prologue_len(branchInStolen, sizeof(branchInStolen)) == 0);
    const uint8_t backJumpIntoStolen[] = { 0x83, 0xEC, 0x08, 0x53, 0x55, 0x85, 0xC0, 0xEB, 0xF7 };
    assert(compute_stolen_prologue_len(backJumpIntoStolen, sizeof(backJumpIntoStolen)) == 0);
    const uint8_t unknownOp[] = { 0x0F, 0x0B, 0x53, 0x55, 0x56, 0x57 };
    assert(compute_stolen_prologue_len(unknownOp, sizeof(unknownOp)) == 0);
  }

  // 7. Inline icon math detector & 3-arg cdecl caller gate.
  {
    const uint8_t t4DrawIcon[] = { 0x8B, 0x48, 0x04, 0x0F, 0xBE, 0x46, 0x01, 0x83, 0xE8, 0x10, 0x0F, 0xAF, 0xC1 };
    assert(has_x86_icon_width_calc(t4DrawIcon, sizeof(t4DrawIcon)));
    const uint8_t unrelatedSub16[] = { 0x83, 0xE8, 0x10, 0x03, 0xC2, 0x89, 0x44, 0x24, 0x08 };
    assert(!has_x86_icon_width_calc(unrelatedSub16, sizeof(unrelatedSub16)));

    // iw5sp-style scheduled mov + fild before `add esp, 0x0c`
    const uint8_t afterCall12[] = { 0x89, 0x44, 0x24, 0x24, 0xDB, 0x44, 0x24, 0x24, 0x83, 0xC4, 0x0C };
    assert(find_cdecl_call_cleanup(afterCall12, sizeof(afterCall12)) == 0x0C);
    // Subsequent `call` before `add esp, 0x0c` must stop cleanly and return 0!
    const uint8_t afterCallOther[] = { 0x50, 0xE8, 0x10, 0x00, 0x00, 0x00, 0x83, 0xC4, 0x0C };
    assert(find_cdecl_call_cleanup(afterCallOther, sizeof(afterCallOther)) == 0);

    CdeclCallerStats c3{};
    record_cdecl_cleanup(c3, 0x0C);
    record_cdecl_cleanup(c3, 0x0C);
    record_cdecl_cleanup(c3, 0x18);  // batched caller ok alongside >=2 clean12
    assert(is_verified_cdecl3_callers(c3));

    CdeclCallerStats cConsole{};
    record_cdecl_cleanup(cConsole, 0x18);
    record_cdecl_cleanup(cConsole, 0x18);
    assert(!is_verified_cdecl3_callers(cConsole));

    CdeclCallerStats c4{};
    record_cdecl_cleanup(c4, 0x10);
    record_cdecl_cleanup(c4, 0x10);
    assert(!is_verified_cdecl3_callers(c4));

    CdeclCallerStats cUsercall{};
    record_cdecl_cleanup(cUsercall, 0x0C);
    record_cdecl_cleanup(cUsercall, 0x0C);
    record_cdecl_cleanup(cUsercall, 0x04);
    assert(!is_verified_cdecl3_callers(cUsercall));
  }
}

static void test_rumble_engine() {
  using namespace iwpad_rumble;
  RumbleEngine eng;

  // Firing with ammo -> immediate punch.
  RumbleInput in{};
  in.nowMs = 1000;
  in.enabled = true;
  in.inGameplay = true;
  in.scale = 1.0f;
  in.firing = true;
  in.hasAmmo = true;
  auto out = eng.update(in);
  assert(out.shouldSend && out.left > 25000 && out.right > 35000);

  // Empty gun -> does NOT sustain fire rumble once initial burst expires.
  in.nowMs = 1200;
  in.hasAmmo = false;
  out = eng.update(in);
  assert(out.shouldSend && out.left == 0 && out.right == 0);

  // Melee + auto-melee impact -> strong burst.
  in.firing = false;
  in.meleeDown = true;
  in.autoMelee = true;
  in.nowMs = 1300;
  out = eng.update(in);
  assert(out.shouldSend && out.left > 50000);

  // Opening pause menu immediately zeroes rumble!
  in.inGameplay = false;
  in.nowMs = 1310;
  out = eng.update(in);
  assert(out.shouldSend && out.left == 0 && out.right == 0);

  // Health drop (damage) triggers scaled heavy burst.
  in.inGameplay = true;
  in.meleeDown = false;
  in.autoMelee = false;
  in.health = 100;
  in.nowMs = 1400;
  (void)eng.update(in);
  in.health = 60;
  in.nowMs = 1420;
  out = eng.update(in);
  assert(out.shouldSend && out.left > 45000);

  // Velocity-delta knockback (explosion / landing) triggers rumble; teleport (>2500) ignored.
  in.health = -1;
  in.hasVelocity = true;
  in.vx = 0; in.vy = 0; in.vz = 0;
  in.nowMs = 2000;
  (void)eng.update(in);
  in.vz = 450.0f;  // knockback impulse
  in.nowMs = 2020;
  out = eng.update(in);
  assert(out.shouldSend && out.left > 35000);

  // Disabling rumble zeroes immediately.
  in.enabled = false;
  in.nowMs = 2030;
  out = eng.update(in);
  assert(out.shouldSend && out.left == 0 && out.right == 0);
}

int main() {
  test_bind_guard();
  test_direct_buttons();
  test_bind_guard_layout_reconciliation();
  test_layouts_and_env_parsers();
  test_look_math_and_yaw_guards();
  test_glyph_pointer_and_text_width_safety();
  test_waw_text_width_with_icons();
  test_x86_prologue_and_waw_text_width_scanner();
  test_rumble_engine();
  puts("IW-Pad universal bind guard, layouts, env parsers, look/yaw guards, glyph safety, and rumble tests passed");
  return 0;
}
