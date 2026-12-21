// Offline tests for WaW universal controller polling, WinMM translation,
// stick projection, menu navigation, cursor guard, and weapon-state mapping.
#include <cassert>
#include <cmath>
#include <cstdio>
#include "../kit/patches/iw-pad-waw-input.hpp"

using namespace waw_input;

static void test_xinput_selector() {
  XInputSelector sel;
  bool present[4] = {false, false, false, false};
  PadSnapshot state[4]{};
  auto pollSlot = [&](int idx, PadSnapshot& dst) {
    if (!present[idx]) return false;
    dst = state[idx];
    return true;
  };
  auto noopLog = [](const char*, int) {};
  PadSnapshot out{};

  // No controllers connected, respects 250 ms cooldown.
  assert(!sel.poll(100, pollSlot, noopLog, out));
  present[2] = true;
  state[2].buttons = kBtnA;
  assert(!sel.poll(200, pollSlot, noopLog, out));  // inside cooldown
  assert(sel.poll(350, pollSlot, noopLog, out));
  assert(sel.slot == 2 && out.buttons == kBtnA);

  // Active slot 2 goes idle while slot 3 becomes active -> auto-switch after 500 ms.
  state[2].buttons = 0;
  present[3] = true;
  state[3].rx = 24000;
  assert(sel.poll(500, pollSlot, noopLog, out));
  assert(sel.slot == 2);  // not yet time to rescan
  assert(sel.poll(900, pollSlot, noopLog, out));
  assert(sel.slot == 3 && out.rx == 24000);

  // Active slot 3 disconnects -> immediate fail-over to slot 1 (no 250 ms wait!).
  present[3] = false;
  present[1] = true;
  state[1].rt = 200;
  assert(sel.poll(910, pollSlot, noopLog, out));
  assert(sel.slot == 1 && out.rt == 200);

  // Idle virtual slot 0 + active slot 2 on initial connect -> picks active slot 2.
  XInputSelector sel2;
  bool p2[4] = {true, false, true, false};
  PadSnapshot s2[4]{};
  s2[2].buttons = kStart;
  assert(sel2.poll(1000, [&](int i, PadSnapshot& d) {
    if (!p2[i]) return false;
    d = s2[i];
    return true;
  }, noopLog, out));
  assert(sel2.slot == 2 && out.buttons == kStart);
}

static void test_dual_pad_arbitrator() {
  DualPadArbitrator arb;
  bool hasX = true, hasW = true;
  PadSnapshot xSnap{}, wSnap{}, out{};
  auto pollX = [&](PadSnapshot& d) { if (!hasX) return false; d = xSnap; return true; };
  auto pollW = [&](PadSnapshot& d) { if (!hasW) return false; d = wSnap; return true; };

  // Static off-center axis on a flight stick / pedal in WinMM must NOT hijack idle XInput.
  wSnap.lx = 25000;
  assert(arb.poll(100, pollX, pollW, out));
  assert(!arb.preferWinmm && out.lx == 0);
  assert(arb.poll(500, pollX, pollW, out));
  assert(!arb.preferWinmm && out.lx == 0);

  // Fresh button press on WinMM-only controller while XInput is idle switches cleanly to WinMM.
  wSnap.buttons = kBtnA;
  assert(arb.poll(800, pollX, pollW, out));
  assert(arb.preferWinmm && out.buttons == kBtnA && out.lx == 25000);

  // Continuing on WinMM keeps streaming sticks/buttons even after button release.
  wSnap.buttons = 0;
  wSnap.rx = -18000;
  assert(arb.poll(820, pollX, pollW, out));
  assert(arb.preferWinmm && out.rx == -18000);

  // Touching XInput immediately takes priority back.
  xSnap.ly = 20000;
  assert(arb.poll(840, pollX, pollW, out));
  assert(!arb.preferWinmm && out.ly == 20000);

  // Static resting trigger already high on a fresh arbitrator must NOT hijack XInput,
  // while a genuine rising-edge trigger press on a WinMM-only pad switches cleanly.
  DualPadArbitrator arbTrig;
  PadSnapshot xIdle{}, wTrig{};
  wTrig.lt = 255;
  assert(arbTrig.poll(100, [&](PadSnapshot& d) { d = xIdle; return true; },
                      [&](PadSnapshot& d) { d = wTrig; return true; }, out));
  assert(!arbTrig.preferWinmm && out.lt == 0);
  wTrig.lt = 0;
  assert(arbTrig.poll(400, [&](PadSnapshot& d) { d = xIdle; return true; },
                      [&](PadSnapshot& d) { d = wTrig; return true; }, out));
  assert(!arbTrig.preferWinmm);
  wTrig.rt = 220;
  assert(arbTrig.poll(700, [&](PadSnapshot& d) { d = xIdle; return true; },
                      [&](PadSnapshot& d) { d = wTrig; return true; }, out));
  assert(arbTrig.preferWinmm && out.rt == 220);

  // When no XInput controller exists, WinMM streams immediately without waiting for a button.
  hasX = false;
  xSnap = {};
  wSnap = {};
  wSnap.ry = 15000;
  assert(arb.poll(860, pollX, pollW, out));
  assert(out.ry == 15000);
}

static void test_winmm_controllers() {
  // 1. Sony DualSense (6-axis HID: Z/R right stick, V/U triggers, Sony face order)
  WinmmCaps ds5{};
  ds5.vendor = 0x054Cu;
  ds5.product = 0x0CE6u;
  ds5.caps = kCapHasZ | kCapHasR | kCapHasU | kCapHasV;
  ds5.numAxes = 6;
  ds5.numButtons = 14;
  ds5.name = L"DualSense Wireless Controller";
  assert(classify_winmm(ds5) == WinmmFamily::sony);
  WinmmRaw r{};
  r.x = 65535; r.y = 0;       // left stick right + up
  r.z = 0;     r.r = 65535;   // right stick left + down
  r.v = 65535; r.u = 32768;   // L2 full, R2 half
  r.buttons = (1u << 0) | (1u << 1) | (1u << 4) | (1u << 9);  // Square, Cross, L1, Options
  r.pov = 4500;               // up-right diagonal
  PadSnapshot s = translate_winmm(ds5, r);
  assert(s.lx > 32000 && s.ly > 32000);
  assert(s.rx < -32000 && s.ry < -32000);
  assert(s.lt == 255 && s.rt >= 126 && s.rt <= 129);
  assert((s.buttons & (kBtnX | kBtnA | kLShoulder | kStart | kDpadUp | kDpadRight)) ==
         (kBtnX | kBtnA | kLShoulder | kStart | kDpadUp | kDpadRight));

  // DualSense digital L2/R2 button 6/7 fallback when analog axes stay at 0
  WinmmRaw rDig{};
  rDig.buttons = (1u << 6) | (1u << 7);
  s = translate_winmm(ds5, rDig);
  assert(s.lt == 255 && s.rt == 255);

  // 2. Nintendo Switch Pro (physical face layout + digital ZL/ZR)
  WinmmCaps sw{};
  sw.vendor = 0x057Eu;
  sw.product = 0x2009u;
  sw.caps = kCapHasZ | kCapHasR;
  sw.numAxes = 4;
  sw.numButtons = 14;
  sw.name = L"Pro Controller";
  assert(classify_winmm(sw) == WinmmFamily::nintendo);
  WinmmRaw rSw{};
  rSw.buttons = (1u << 0) | (1u << 1) | (1u << 6) | (1u << 8) | (1u << 11);  // B(south)->A, A(east)->B, ZL, Minus, R3
  rSw.pov = 27000;  // left
  s = translate_winmm(sw, rSw);
  assert((s.buttons & (kBtnA | kBtnB | kBack | kRThumb | kDpadLeft)) ==
         (kBtnA | kBtnB | kBack | kRThumb | kDpadLeft));
  assert(s.lt == 255 && s.rt == 0);

  // 3. Logitech F310 / Dual Action D-mode (4-axis DirectInput, Sony-style face order)
  WinmmCaps logi{};
  logi.vendor = 0x046Du;
  logi.product = 0xC216u;
  logi.caps = kCapHasZ | kCapHasR;
  logi.numAxes = 4;
  logi.numButtons = 12;
  logi.name = L"Logitech Dual Action";
  assert(classify_winmm(logi) == WinmmFamily::logitechDirect);
  WinmmRaw rLogi{};
  rLogi.z = 65535; rLogi.r = 0;
  rLogi.buttons = (1u << 2) | (1u << 7) | (1u << 10);  // Circle->B, R2, L3
  s = translate_winmm(logi, rLogi);
  assert(s.rx > 32000 && s.ry > 32000 && s.rt == 255);
  assert((s.buttons & (kBtnB | kLThumb)) == (kBtnB | kLThumb));

  // 4. Classic 5-axis Windows Xbox/XInput WinMM (U/R right stick, shared Z triggers)
  WinmmCaps xb{};
  xb.vendor = 0x045Eu;
  xb.product = 0x028Eu;
  xb.caps = kCapHasZ | kCapHasR | kCapHasU;  // no V
  xb.numAxes = 5;
  xb.numButtons = 10;
  xb.name = L"Controller (XBOX 360 For Windows)";
  assert(classify_winmm(xb) == WinmmFamily::xboxGeneric);
  WinmmRaw rXb{};
  rXb.u = 65535; rXb.r = 0;  // right stick right + up
  rXb.z = 0;                 // Z < mid => RT
  rXb.buttons = (1u << 0) | (1u << 6) | (1u << 7);  // A, Back, Start
  s = translate_winmm(xb, rXb);
  assert(s.rx > 32000 && s.ry > 32000 && s.rt == 255 && s.lt == 0);
  assert((s.buttons & (kBtnA | kBack | kStart)) == (kBtnA | kBack | kStart));
  rXb.z = 65535;             // Z > mid => LT
  s = translate_winmm(xb, rXb);
  assert(s.lt == 255 && s.rt == 0);

  // 5. Generic 4-axis 12-button HID pad with custom non-65535 axis ranges (0..255)
  WinmmCaps gen{};
  gen.vendor = 0x1234u;
  gen.caps = kCapHasZ | kCapHasR;
  gen.numAxes = 4;
  gen.numButtons = 12;
  gen.xMin = 0; gen.xMax = 255;
  gen.yMin = 0; gen.yMax = 255;
  gen.zMin = 0; gen.zMax = 255;
  gen.rMin = 0; gen.rMax = 255;
  WinmmRaw rGen{};
  rGen.x = 255; rGen.y = 0; rGen.z = 0; rGen.r = 255;
  rGen.buttons = (1u << 3) | (1u << 6) | (1u << 9);  // Y, L2, Start
  s = translate_winmm(gen, rGen);
  assert(s.lx > 32000 && s.ly > 32000 && s.rx < -32000 && s.ry < -32000);
  assert(s.lt == 255 && (s.buttons & (kBtnY | kStart)) == (kBtnY | kStart));

  // 6. Wine XInput-mapped DS4 / DualSense / Switch Pro via WinMM: keeps Sony/Nintendo VID/PID
  //    but exposes standard 5-axis (X,Y,Z,R,U, no V), 10-button XInput layout.
  for (uint16_t vid : { uint16_t(0x054Cu), uint16_t(0x057Eu) }) {
    WinmmCaps wxi{};
    wxi.vendor = vid;
    wxi.product = vid == 0x054Cu ? 0x09CCu : 0x2009u;
    wxi.caps = kCapHasZ | kCapHasR | kCapHasU;  // no V
    wxi.numAxes = 5;
    wxi.numButtons = 10;
    wxi.name = L"Wine joystick driver";
    assert(is_xinput_winmm_layout(wxi));
    assert(classify_winmm(wxi) == WinmmFamily::xboxGeneric);
    WinmmRaw rw{};
    rw.u = 65535; rw.r = 0;   // RS right + up
    rw.z = 65535;             // LT via shared Z axis
    rw.buttons = (1u << 0) | (1u << 7) | (1u << 9);  // A, Start, R3 (Xbox 10-button order)
    s = translate_winmm(wxi, rw);
    assert(s.rx > 32000 && s.ry > 32000 && s.lt == 255 && s.rt == 0);
    assert((s.buttons & (kBtnA | kStart | kRThumb)) == (kBtnA | kStart | kRThumb));
  }

  // 7. Third-party / licensed / clone wired PS4 USB controller under Wine WinMM:
  //    szPname is "Wine joystick driver", 6 axes (hasZ|hasR|hasU|hasV), 14 buttons.
  for (uint16_t vid : { uint16_t(0x0F0Du), uint16_t(0x146Bu), uint16_t(0x20D6u), uint16_t(0x0C12u) }) {
    WinmmCaps ps4t{};
    ps4t.vendor = vid;
    ps4t.product = 0x0001u;
    ps4t.caps = kCapHasZ | kCapHasR | kCapHasU | kCapHasV;
    ps4t.numAxes = 6;
    ps4t.numButtons = 14;
    ps4t.name = L"Wine joystick driver";
    assert(classify_winmm(ps4t) == WinmmFamily::sony);
    WinmmRaw rp{};
    rp.z = 65535; rp.r = 0;     // RS right + up
    rp.v = 65535; rp.u = 0;     // L2 full
    rp.buttons = (1u << 1) | (1u << 6) | (1u << 9) | (1u << 11);  // Cross->A, digital L2, Options->Start, R3
    s = translate_winmm(ps4t, rp);
    assert(s.rx > 32000 && s.ry > 32000 && s.lt == 255 && s.rt == 0);
    assert((s.buttons & (kBtnA | kStart | kRThumb)) == (kBtnA | kStart | kRThumb));
    assert((s.buttons & (kBack | kLThumb)) == 0);
  }

  // 8. Unknown 6-axis 12-button generic HID pad must NOT fall into 10-button Xbox layout
  //    (where L2/R2 bits 6/7 would fire Back/Start and L3/R3 bits 10/11 would be dropped).
  WinmmCaps gen6{};
  gen6.vendor = 0x9999u;
  gen6.caps = kCapHasZ | kCapHasR | kCapHasU | kCapHasV;
  gen6.numAxes = 6;
  gen6.numButtons = 12;
  gen6.name = L"Wine joystick driver";
  WinmmRaw rg6{};
  rg6.buttons = (1u << 6) | (1u << 7) | (1u << 10) | (1u << 11);  // digital L2, R2, L3, R3
  s = translate_winmm(gen6, rg6);
  assert(s.lt == 255 && s.rt == 255);
  assert((s.buttons & (kLThumb | kRThumb)) == (kLThumb | kRThumb));
  assert((s.buttons & (kBack | kStart)) == 0);
}

static void test_stick_and_menu_helpers() {
  int fwd = 0, right = 0;
  project_move_stick(0.0f, 1.0f, fwd, right);
  assert(fwd == 127 && right == 0);
  const float diag = std::sqrt(0.5f);
  project_move_stick(diag, diag, fwd, right);
  assert(fwd == 127 && right == 127);
  project_move_stick(-diag, -diag, fwd, right);
  assert(fwd == -127 && right == -127);
  project_move_stick(0.0f, 0.0f, fwd, right);
  assert(fwd == 0 && right == 0);

  // Menu stick hysteresis + single-axis + D-pad priority
  MenuDir d = MenuDir::neutral;
  d = navigate_menu_stick(d, 0.0f, 0.40f, false);
  assert(d == MenuDir::neutral);
  d = navigate_menu_stick(d, 0.15f, 0.55f, false);
  assert(d == MenuDir::up);
  d = navigate_menu_stick(d, 0.10f, 0.35f, false);
  assert(d == MenuDir::up);  // hysteresis holds
  d = navigate_menu_stick(d, 0.10f, 0.20f, false);
  assert(d == MenuDir::neutral);
  d = navigate_menu_stick(MenuDir::up, 0.0f, 0.90f, true);
  assert(d == MenuDir::neutral);  // D-pad overrides stick

  // MenuCursorGuard suppresses jitter while letting gradual real mouse moves restore control
  MenuCursorGuard guard;
  bool padInUse = true;
  assert(!guard.allow_mouse_move(320.0f, 240.0f, padInUse));
  assert(padInUse);
  assert(!guard.allow_mouse_move(322.0f, 240.0f, padInUse));  // +2 px
  assert(padInUse);
  assert(!guard.allow_mouse_move(324.0f, 240.0f, padInUse));  // +4 px from anchor
  assert(padInUse);
  assert(!guard.allow_mouse_move(326.0f, 240.0f, padInUse));  // +6 px from anchor
  assert(padInUse);
  assert(guard.allow_mouse_move(328.0f, 240.0f, padInUse));   // +8 px > 6 -> restores mouse!
  assert(!padInUse);
  assert(guard.allow_mouse_move(329.0f, 240.0f, padInUse));   // mouse mode stays active

  // T4 weapon state mapping
  assert(map_waw_weapon_state(0) == 0);
  for (int ws = 7; ws <= 11; ++ws) assert(map_waw_weapon_state(ws) == 8);
  for (int ws = 26; ws <= 28; ++ws) assert(map_waw_weapon_state(ws) == 0);
  assert(map_waw_weapon_state(15) == 15);
}

int main() {
  test_xinput_selector();
  test_dual_pad_arbitrator();
  test_winmm_controllers();
  test_stick_and_menu_helpers();
  puts("WaW universal controller input, WinMM families, stick projection, menu guard and weapon states passed");
}
