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

  // Drift-resistant XInput selection: worn stick on slot 0 (~9500 static drift)
  // must NOT block switching to active slot 1, and worn stick on slot 2 (~10000)
  // must NOT steal control from idle slot 1.
  XInputSelector selDrift;
  bool pD[4] = {true, true, true, false};
  PadSnapshot sD[4]{};
  sD[0].lx = 9500;
  sD[2].rx = -10000;
  auto pollD = [&](int i, PadSnapshot& d) { if (!pD[i]) return false; d = sD[i]; return true; };
  assert(selDrift.poll(2000, pollD, noopLog, out));
  assert(selDrift.slot == 0);
  // Steady-state 100 ms rescan: slot 2 static drift stays ignored, slot 1 button press wins.
  assert(selDrift.poll(2260, pollD, noopLog, out));
  assert(selDrift.slot == 0);  // slot 2 static drift rejected!
  sD[1].buttons = kBtnX;
  assert(selDrift.poll(2360, pollD, noopLog, out));
  assert(selDrift.slot == 1 && out.buttons == kBtnX);
  // Slot 1 goes idle; slot 0 and slot 2 static drift still cannot hijack slot 1.
  sD[1].buttons = 0;
  assert(selDrift.poll(2500, pollD, noopLog, out));
  assert(selDrift.slot == 1);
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

  // Fast 32 ms WinMM probe catches a short ~50 ms button tap while XInput is idle,
  // and static drift on XInput slot 0 cannot reclaim control from active WinMM pad.
  DualPadArbitrator arbFast;
  PadSnapshot xDrift{}, wPad{};
  xDrift.lx = 9000;  // worn XInput stick resting off-center
  auto pollXD = [&](PadSnapshot& d) { d = xDrift; return true; };
  auto pollWP = [&](PadSnapshot& d) { d = wPad; return true; };
  assert(arbFast.poll(100, pollXD, pollWP, out));  // records baselines
  assert(!arbFast.preferWinmm);
  wPad.buttons = kBtnA;  // quick tap at t=132 ms (32 ms later)
  assert(arbFast.poll(132, pollXD, pollWP, out));
  assert(arbFast.preferWinmm && out.buttons == kBtnA);
  wPad.buttons = 0;      // released at t=164 ms; XInput still has static drift lx=9000
  assert(arbFast.poll(164, pollXD, pollWP, out));
  assert(arbFast.preferWinmm);  // static drift did NOT reclaim!
  // Genuine new XInput press reclaims immediately.
  xDrift.buttons = kStart;
  assert(arbFast.poll(180, pollXD, pollWP, out));
  assert(!arbFast.preferWinmm && out.buttons == kStart);

  // WinMM stick movement (>11000 delta from baseline) switches from idle XInput to WinMM.
  xDrift.buttons = 0;
  wPad.rx = 18000;
  assert(arbFast.poll(220, pollXD, pollWP, out));
  assert(arbFast.preferWinmm && out.rx == 18000);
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

  // 9. Sony DualShock 3 raw HID (054c:0268) button order + digital L2/R2 + PlayStation detection
  WinmmCaps ds3{};
  ds3.vendor = 0x054Cu;
  ds3.product = 0x0268u;
  ds3.caps = kCapHasZ | kCapHasR | kCapHasU | kCapHasV;
  ds3.numAxes = 6;
  ds3.numButtons = 17;
  ds3.name = L"Wine joystick driver";
  assert(classify_winmm(ds3) == WinmmFamily::sonyDs3);
  assert(is_playstation_caps(ds3));
  WinmmRaw rDs3{};
  rDs3.buttons = (1u << 0) | (1u << 3) | (1u << 4) | (1u << 8) | (1u << 9) |
                 (1u << 10) | (1u << 14) | (1u << 15);  // Select, Start, Up, L2, R2, L1, Cross, Square
  s = translate_winmm(ds3, rDs3);
  assert((s.buttons & (kBack | kStart | kDpadUp | kLShoulder | kBtnA | kBtnX)) ==
         (kBack | kStart | kDpadUp | kLShoulder | kBtnA | kBtnX));
  assert(s.lt == 255 && s.rt == 255);

  // 10. Expanded third-party PS4/PS5 HID vendors under Wine WinMM + Touchpad click (bit 13 -> Back)
  for (uint16_t vid : { uint16_t(0x044Fu), uint16_t(0x1532u), uint16_t(0x2563u),
                        uint16_t(0x2C22u), uint16_t(0x2E95u), uint16_t(0x3285u), uint16_t(0x9886u) }) {
    WinmmCaps tp{};
    tp.vendor = vid;
    tp.product = vid == 0x1532u ? 0x1000u : 0x0001u;
    tp.caps = kCapHasZ | kCapHasR | kCapHasU | kCapHasV;
    tp.numAxes = 6;
    tp.numButtons = 14;
    tp.name = L"Wine joystick driver";
    assert(classify_winmm(tp) == WinmmFamily::sony);
    assert(is_playstation_caps(tp));
    WinmmRaw rTp{};
    rTp.buttons = (1u << 13);  // Touchpad click -> Back
    s = translate_winmm(tp, rTp);
    assert((s.buttons & kBack) == kBack);
  }

  // 11. Xbox Series / Elite / 8BitDo 5-axis 11-16 button pad stays on Xbox 10-button layout
  WinmmCaps xbSeries{};
  xbSeries.vendor = 0x045Eu;
  xbSeries.product = 0x0B12u;
  xbSeries.caps = kCapHasZ | kCapHasR | kCapHasU;  // 5 axes, no V
  xbSeries.numAxes = 5;
  xbSeries.numButtons = 12;
  xbSeries.name = L"Wine joystick driver";
  assert(is_xinput_winmm_layout(xbSeries));
  assert(classify_winmm(xbSeries) == WinmmFamily::xboxGeneric);
  assert(!is_playstation_caps(xbSeries));
  WinmmRaw rXbs{};
  rXbs.buttons = (1u << 6) | (1u << 7);  // Back, Start (must NOT become LT/RT!)
  s = translate_winmm(xbSeries, rXbs);
  assert((s.buttons & (kBack | kStart)) == (kBack | kStart));
  assert(s.lt == 0 && s.rt == 0);

  // 12. Google Stadia (18d1:9400) -> xboxGeneric
  WinmmCaps stadia{};
  stadia.vendor = 0x18D1u;
  stadia.product = 0x9400u;
  stadia.caps = kCapHasZ | kCapHasR | kCapHasU | kCapHasV;
  stadia.numAxes = 6;
  stadia.numButtons = 15;
  stadia.name = L"Wine joystick driver";
  assert(classify_winmm(stadia) == WinmmFamily::xboxGeneric);

  // 13. Wine 6-axis WinmmBaseline: hid_device_add_gamepad (Z=LT, R=RT, V=RX, U=RY)
  WinmmCaps wine6x{};
  wine6x.vendor = 0x2DC8u;  // 8BitDo generic 6-axis HID
  wine6x.caps = kCapHasZ | kCapHasR | kCapHasU | kCapHasV;
  wine6x.numAxes = 6;
  wine6x.numButtons = 12;
  wine6x.name = L"Wine joystick driver";
  WinmmBaseline base6x{};
  WinmmRaw rest6x{};
  rest6x.x = 32768; rest6x.y = 32768;
  rest6x.z = 0; rest6x.r = 0; rest6x.u = 32768; rest6x.v = 32768;
  s = translate_winmm(wine6x, rest6x, &base6x);
  assert(base6x.valid && base6x.sixAxis == WinmmBaseline::SixAxisMode::xinputZLT_RRT_VRS_URS);
  assert(s.lt == 0 && s.rt == 0 && std::abs(s.rx) < 100 && std::abs(s.ry) < 100);
  WinmmRaw pull6x = rest6x;
  pull6x.z = 65535; pull6x.r = 32768; pull6x.v = 65535; pull6x.u = 0;
  s = translate_winmm(wine6x, pull6x, &base6x);
  assert(s.lt == 255 && s.rt >= 126 && s.rt <= 129 && s.rx > 32000 && s.ry > 32000);

  // 14. WineBus SDL unmapped 6-axis (Z=RX, V=RY, U=LT, R=RT)
  WinmmBaseline baseSdl{};
  WinmmRaw restSdl{};
  restSdl.x = 32768; restSdl.y = 32768;
  restSdl.z = 32768; restSdl.v = 32768; restSdl.u = 0; restSdl.r = 0;
  s = translate_winmm(wine6x, restSdl, &baseSdl);
  assert(baseSdl.valid && baseSdl.sixAxis == WinmmBaseline::SixAxisMode::sdlZRX_RRT_ULT_VRY);
  WinmmRaw pullSdl = restSdl;
  pullSdl.z = 0; pullSdl.v = 0; pullSdl.u = 65535; pullSdl.r = 65535;
  s = translate_winmm(wine6x, pullSdl, &baseSdl);
  assert(s.rx < -32000 && s.ry > 32000 && s.lt == 255 && s.rt == 255);

  // 15. Trigger baseline normalization: mid-resting (0x8000) and inverted max-resting (0xFFFF)
  WinmmBaseline baseMid{};
  WinmmRaw restMid{};
  restMid.z = 32768; restMid.r = 32768; restMid.v = 32768; restMid.u = 32768;
  s = translate_winmm(ds5, restMid, &baseMid);
  assert(s.lt == 0 && s.rt == 0);
  WinmmRaw pullMid = restMid;
  pullMid.v = 65535; pullMid.u = 0;
  s = translate_winmm(ds5, pullMid, &baseMid);
  assert(s.lt == 255 && s.rt == 255);

  WinmmBaseline baseInv{};
  WinmmRaw restInv{};
  restInv.z = 32768; restInv.r = 32768; restInv.v = 65535; restInv.u = 65535;
  s = translate_winmm(ds5, restInv, &baseInv);
  assert(s.lt == 0 && s.rt == 0);
  WinmmRaw pullInv = restInv;
  pullInv.v = 0; pullInv.u = 32768;
  s = translate_winmm(ds5, pullInv, &baseInv);
  assert(s.lt == 255 && s.rt >= 126 && s.rt <= 129);

  // 16. 5-axis Wine HID variant (hasZ|hasU|hasV, !hasR): V=RX, U=RY, Z=shared triggers
  WinmmCaps wine5uv{};
  wine5uv.vendor = 0x045Eu;
  wine5uv.product = 0x028Eu;
  wine5uv.caps = kCapHasZ | kCapHasU | kCapHasV;
  wine5uv.numAxes = 5;
  wine5uv.numButtons = 10;
  wine5uv.name = L"Wine joystick driver";
  WinmmRaw r5uv{};
  r5uv.v = 65535; r5uv.u = 0;  // right stick right + up
  r5uv.z = 0;                  // shared Z -> RT full
  s = translate_winmm(wine5uv, r5uv);
  assert(s.rx > 32000 && s.ry > 32000 && s.rt == 255 && s.lt == 0);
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
  assert(map_waw_weapon_state(5) == 5);  // WEAPON_FIRING
  for (int ws = 7; ws <= 11; ++ws) assert(map_waw_weapon_state(ws) == 8);
  assert(map_waw_weapon_state(12) == 13);  // WEAPON_MELEE_INIT must not alias MW2 reload end (12)
  assert(map_waw_weapon_state(13) == 13);
  for (int ws = 26; ws <= 28; ++ws) assert(map_waw_weapon_state(ws) == 0);
  assert(map_waw_weapon_state(15) == 15);

  // XInput rumble slot stays live across transient WinMM probes on the same device
  // and drops immediately to -1 when disconnected or when XInput has no attached slot.
  assert(active_xinput_slot(0, true) == 0);
  assert(active_xinput_slot(3, true) == 3);
  assert(active_xinput_slot(-1, true) == -1);
  assert(active_xinput_slot(4, true) == -1);
  assert(active_xinput_slot(0, false) == -1);
  {
    XInputSelector xsel;
    DualPadArbitrator arb;
    bool hasX = true;
    PadSnapshot xState{}, wState{}, out{};
    auto pollX = [&](PadSnapshot& dst) {
      return xsel.poll(100, [&](int idx, PadSnapshot& s) {
        if (!hasX || idx != 0) return false;
        s = xState;
        return true;
      }, [](const char*, int) {}, dst);
    };
    auto pollW = [&](PadSnapshot& dst) { dst = wState; return true; };
    bool conn = arb.poll(100, pollX, pollW, out);
    assert(conn && xsel.slot == 0 && !arb.preferWinmm);
    assert(active_xinput_slot(xsel.slot, conn) == 0);
    // Transient WinMM button probe flips preferWinmm=true while XInput slot 0 stays attached.
    wState.buttons = kBtnA;
    conn = arb.poll(140, pollX, pollW, out);
    assert(conn && arb.preferWinmm && xsel.slot == 0);
    assert(active_xinput_slot(xsel.slot, conn) == 0);
    // Once XInput actually disconnects, xsel.slot becomes -1 and rumble slot clears.
    hasX = false;
    conn = arb.poll(180, pollX, pollW, out);
    assert(conn && xsel.slot == -1);
    assert(active_xinput_slot(xsel.slot, conn) == -1);
  }
}

int main() {
  test_xinput_selector();
  test_dual_pad_arbitrator();
  test_winmm_controllers();
  test_stick_and_menu_helpers();
  puts("WaW universal controller input, WinMM families, stick projection, menu guard and weapon states passed");
}
