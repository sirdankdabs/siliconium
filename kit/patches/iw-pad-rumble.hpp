// SPDX-License-Identifier: GPL-3.0-only
// Controller rumble state machine and non-blocking Win32 XInputSetState worker.
// State machine is platform-independent for host C++20 unit tests.
#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>

#ifdef _WIN32
#include <atomic>
#include <windows.h>
#include <xinput.h>
#endif

namespace iwpad_rumble {

struct RumbleInput {
  uint32_t nowMs = 0;
  bool enabled = true;        // gpad_rumble && gpad_enabled && pad.connected && pad_in_use
  bool inGameplay = false;    // !(catchers & (UI | CONSOLE)) && !noLook
  float scale = 0.75f;        // gpad_rumble_scale (0.0..1.0)
  bool firing = false;        // active fire button held
  bool hasAmmo = true;
  bool reloading = false;
  bool meleeDown = false;     // active melee button held
  bool autoMelee = false;     // AimAssist auto-melee lunge active
  bool fragDown = false;      // active frag button held
  bool tacticalDown = false;  // active tactical/smoke button held
  bool stunned = false;       // shellshock / stun state
  bool hasVelocity = false;
  float vx = 0.0f, vy = 0.0f, vz = 0.0f;
  int health = -1;            // optional player health (>= 0 when known)
};

struct RumbleOutput {
  uint16_t left = 0;   // low-frequency heavy motor (0..65535)
  uint16_t right = 0;  // high-frequency sharp motor (0..65535)
  bool shouldSend = false;
};

struct RumbleEngine {
  struct Burst {
    float left = 0.0f;
    float right = 0.0f;
    uint32_t startMs = 0;
    uint32_t durationMs = 0;

    void trigger(uint32_t now, float l, float r, uint32_t dur) {
      // Keep the stronger of an ongoing burst and a new burst.
      float curL = 0.0f, curR = 0.0f;
      sample(now, curL, curR);
      left = std::fmax(curL, l);
      right = std::fmax(curR, r);
      startMs = now;
      durationMs = dur;
    }

    void sample(uint32_t now, float& outL, float& outR) const {
      if (durationMs == 0) { outL = outR = 0.0f; return; }
      const uint32_t elapsed = now - startMs;
      if (elapsed >= durationMs) { outL = outR = 0.0f; return; }
      const float remain = 1.0f - float(elapsed) / float(durationMs);
      outL = left * remain;
      outR = right * remain;
    }

    void clear() { left = right = 0.0f; startMs = durationMs = 0; }
  };

  bool prevFiring = false;
  bool prevMelee = false;
  bool prevAutoMelee = false;
  bool prevFrag = false;
  bool prevTactical = false;
  bool prevReloading = false;
  bool hasPrevVel = false;
  float prevVx = 0.0f, prevVy = 0.0f, prevVz = 0.0f;
  uint32_t prevVelMs = 0;
  int prevHealth = -1;
  uint32_t fireStartMs = 0;

  Burst recoilBurst{};
  Burst impactBurst{};
  Burst eventBurst{};

  uint16_t lastSentLeft = 0;
  uint16_t lastSentRight = 0;
  uint32_t lastSendMs = 0;
  bool everSent = false;

  void clear_active() {
    recoilBurst.clear();
    impactBurst.clear();
    eventBurst.clear();
    prevFiring = prevMelee = prevAutoMelee = prevFrag = prevTactical = prevReloading = false;
    hasPrevVel = false;
    prevHealth = -1;
  }

  RumbleOutput update(const RumbleInput& in) {
    RumbleOutput out{};
    const float scale = std::isfinite(in.scale) ? std::clamp(in.scale, 0.0f, 1.0f) : 0.75f;
    if (!in.enabled || !in.inGameplay || scale <= 0.0f) {
      clear_active();
      if (lastSentLeft != 0 || lastSentRight != 0 || !everSent) {
        lastSentLeft = lastSentRight = 0;
        lastSendMs = in.nowMs;
        everSent = true;
        out.shouldSend = true;
      }
      return out;
    }

    bool sharpOnset = false;

    // 1. Firing recoil: strong initial punch + pulsing sustained fire rumble.
    const bool activeFire = in.firing && in.hasAmmo && !in.reloading;
    if (activeFire && !prevFiring) {
      fireStartMs = in.nowMs;
      recoilBurst.trigger(in.nowMs, 0.52f, 0.72f, 95u);
      sharpOnset = true;
    }
    prevFiring = activeFire;

    // 2. Melee swing / auto-melee lunge connect.
    if (in.meleeDown && !prevMelee) {
      eventBurst.trigger(in.nowMs, 0.62f, 0.38f, 130u);
      sharpOnset = true;
    }
    if (in.autoMelee && !prevAutoMelee) {
      impactBurst.trigger(in.nowMs, 0.85f, 0.55f, 175u);
      sharpOnset = true;
    }
    prevMelee = in.meleeDown;
    prevAutoMelee = in.autoMelee;

    // 3. Grenade / tactical throw.
    if ((in.fragDown && !prevFrag) || (in.tacticalDown && !prevTactical)) {
      eventBurst.trigger(in.nowMs, 0.42f, 0.35f, 110u);
      sharpOnset = true;
    }
    prevFrag = in.fragDown;
    prevTactical = in.tacticalDown;

    // 4. Reload start / completion subtle tactile click.
    if (in.reloading != prevReloading) {
      eventBurst.trigger(in.nowMs, 0.14f, 0.28f, 55u);
    }
    prevReloading = in.reloading;

    // 5. Player damage (when health is observable and dropped).
    if (in.health >= 0) {
      if (prevHealth > 0 && in.health < prevHealth) {
        const float dmg = std::clamp(float(prevHealth - in.health) / 50.0f, 0.25f, 1.0f);
        impactBurst.trigger(in.nowMs, 0.50f + 0.45f * dmg, 0.32f + 0.38f * dmg, 220u);
        sharpOnset = true;
      }
      prevHealth = in.health;
    } else {
      prevHealth = -1;
    }

    // 6. Sudden velocity impulse (explosion blast knockback / hard landing).
    if (in.hasVelocity && std::isfinite(in.vx) && std::isfinite(in.vy) && std::isfinite(in.vz)) {
      if (hasPrevVel && (in.nowMs - prevVelMs) <= 100u) {
        const float dx = in.vx - prevVx;
        const float dy = in.vy - prevVy;
        const float dz = in.vz - prevVz;
        const float dv = std::sqrt(dx * dx + dy * dy + dz * dz);
        // Ignore teleports/respawns (> 2500 u/s) and normal movement (< 260 u/s).
        if (dv >= 260.0f && dv <= 2500.0f) {
          const float k = std::clamp((dv - 260.0f) / 600.0f, 0.2f, 1.0f);
          impactBurst.trigger(in.nowMs, 0.48f + 0.47f * k, 0.22f + 0.30f * k, 240u);
          sharpOnset = true;
        }
      }
      prevVx = in.vx; prevVy = in.vy; prevVz = in.vz;
      prevVelMs = in.nowMs;
      hasPrevVel = true;
    } else {
      hasPrevVel = false;
    }

    // Mix active sources.
    float left = 0.0f, right = 0.0f;
    auto mix = [&](float l, float r) {
      if (l > left) left = l;
      if (r > right) right = r;
    };

    float bl = 0.0f, br = 0.0f;
    recoilBurst.sample(in.nowMs, bl, br);
    mix(bl, br);
    impactBurst.sample(in.nowMs, bl, br);
    mix(bl, br);
    eventBurst.sample(in.nowMs, bl, br);
    mix(bl, br);

    if (activeFire) {
      // Rhythmic ~10 Hz cadence for full-auto weapons after initial shot punch.
      const uint32_t phase = (in.nowMs - fireStartMs) % 100u;
      const float pulse = (phase < 55u) ? 1.0f : 0.65f;
      mix(0.46f * pulse, 0.64f * pulse);
    }

    if (in.stunned) {
      mix(0.45f, 0.20f);
    }

    left = std::clamp(left * scale, 0.0f, 1.0f);
    right = std::clamp(right * scale, 0.0f, 1.0f);
    out.left = uint16_t(std::lround(left * 65535.0f));
    out.right = uint16_t(std::lround(right * 65535.0f));

    // Coalesce steady updates to ~30 Hz (33 ms), dispatch stops and sharp
    // bursts immediately, and send periodic heartbeats (<200 ms) while nonzero
    // so sustained stun rumble never trips the worker's 400 ms stall watchdog.
    const bool stopping = (out.left == 0 && out.right == 0 &&
                           (lastSentLeft != 0 || lastSentRight != 0));
    const bool changed = (out.left != lastSentLeft || out.right != lastSentRight);
    const bool intervalElapsed = !everSent || (in.nowMs - lastSendMs) >= 33u;
    const bool heartbeat = (out.left != 0 || out.right != 0) && everSent &&
                           (in.nowMs - lastSendMs) >= 180u;
    if (stopping || heartbeat || (changed && (sharpOnset || intervalElapsed))) {
      lastSentLeft = out.left;
      lastSentRight = out.right;
      lastSendMs = in.nowMs;
      everSent = true;
      out.shouldSend = true;
    }
    return out;
  }
};

#ifdef _WIN32
// Asynchronous XInputSetState worker thread: never blocks the game's render /
// event thread and automatically zeroes motors on slot switches, loading hangs
// (>400 ms idle), or DLL unload.
struct RumbleWorker {
  using XInputSetState_t = DWORD(WINAPI*)(DWORD, XINPUT_VIBRATION*);

  XInputSetState_t setState = nullptr;
  HANDLE thread = nullptr;
  HANDLE wakeEvent = nullptr;
  HANDLE workerEvent = nullptr;
  HMODULE pinnedModule = nullptr;
  std::atomic<bool> stopFlag{false};
  std::atomic<bool> workerAlive{false};
  std::atomic<uint32_t> firstErrCode{0};
  std::atomic<int> firstErrSlot{-1};
  std::atomic<bool> loggedErr{false};
  // Packed target: bits 0..15 left, 16..31 right, 32..39 slot (0xFF = none), 40..63 seq
  std::atomic<uint64_t> desired{uint64_t(0xFFu) << 32};
  uint32_t seq = 0;

  static uint64_t pack(int slot, uint16_t left, uint16_t right, uint32_t s) {
    const uint64_t sl = (slot >= 0 && slot < 4) ? uint64_t(slot) : 0xFFull;
    return uint64_t(left) | (uint64_t(right) << 16) | (sl << 32) | (uint64_t(s & 0xFFFFFFu) << 40);
  }

  static DWORD WINAPI thread_proc(LPVOID param) {
    auto* self = static_cast<RumbleWorker*>(param);
    HANDLE ev = self->workerEvent;
    HMODULE mod = self->pinnedModule;
    int activeSlot = -1;
    uint16_t activeLeft = 0, activeRight = 0;
    uint32_t lastSeq = 0;
    DWORD lastActiveTick = GetTickCount();

    auto apply = [&](int slot, uint16_t l, uint16_t r) {
      if (!self->setState || slot < 0 || slot >= 4) return;
      XINPUT_VIBRATION vib{l, r};
      DWORD err = self->setState(DWORD(slot), &vib);
      if (err != ERROR_SUCCESS && !self->loggedErr.exchange(true, std::memory_order_acq_rel)) {
        self->firstErrSlot.store(slot, std::memory_order_release);
        self->firstErrCode.store(uint32_t(err), std::memory_order_release);
      }
    };

    while (!self->stopFlag.load(std::memory_order_acquire)) {
      DWORD waitRes = ev ? WaitForSingleObject(ev, 100) : WAIT_TIMEOUT;
      if (self->stopFlag.load(std::memory_order_acquire)) break;

      const uint64_t cur = self->desired.load(std::memory_order_acquire);
      const uint16_t wantLeft = uint16_t(cur & 0xFFFFu);
      const uint16_t wantRight = uint16_t((cur >> 16) & 0xFFFFu);
      const uint32_t rawSlot = uint32_t((cur >> 32) & 0xFFu);
      const int wantSlot = (rawSlot < 4u) ? int(rawSlot) : -1;
      const uint32_t curSeq = uint32_t((cur >> 40) & 0xFFFFFFu);

      if (curSeq != lastSeq) {
        lastSeq = curSeq;
        lastActiveTick = GetTickCount();
        if (activeSlot >= 0 && activeSlot != wantSlot && (activeLeft != 0 || activeRight != 0)) {
          apply(activeSlot, 0, 0);
          activeLeft = activeRight = 0;
        }
        activeSlot = wantSlot;
        if (activeSlot >= 0) {
          apply(activeSlot, wantLeft, wantRight);
          activeLeft = wantLeft;
          activeRight = wantRight;
        }
      } else if (waitRes == WAIT_TIMEOUT && activeSlot >= 0 &&
                 (activeLeft != 0 || activeRight != 0) &&
                 (GetTickCount() - lastActiveTick) > 400u) {
        // Watchdog: zero stuck motors if the game thread stalled in a load screen.
        apply(activeSlot, 0, 0);
        activeLeft = activeRight = 0;
      }
    }

    if (activeSlot >= 0 && (activeLeft != 0 || activeRight != 0)) {
      apply(activeSlot, 0, 0);
    }
    if (ev) CloseHandle(ev);
    self->workerAlive.store(false, std::memory_order_release);
    if (mod) FreeLibraryAndExitThread(mod, 0);
    return 0;
  }

  void start(XInputSetState_t fn) {
    if (!fn || thread || workerAlive.load(std::memory_order_acquire)) return;
    setState = fn;
    stopFlag.store(false, std::memory_order_release);
    firstErrCode.store(0, std::memory_order_release);
    firstErrSlot.store(-1, std::memory_order_release);
    loggedErr.store(false, std::memory_order_release);
    wakeEvent = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    if (!wakeEvent) return;
    // Duplicate wakeEvent so main thread and worker thread each own an independent
    // kernel handle reference (closing one can never race with SetEvent/Wait on the other).
    workerEvent = nullptr;
    if (!DuplicateHandle(GetCurrentProcess(), wakeEvent, GetCurrentProcess(),
                         &workerEvent, 0, FALSE, DUPLICATE_SAME_ACCESS)) {
      CloseHandle(wakeEvent);
      wakeEvent = nullptr;
      return;
    }
    // Pin our DLL refcount for the worker thread's lifetime so an explicit
    // FreeLibrary can never unmap code/globals while XInputSetState is in flight.
    pinnedModule = nullptr;
    GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS,
                       reinterpret_cast<LPCWSTR>(&thread_proc), &pinnedModule);
    workerAlive.store(true, std::memory_order_release);
    thread = CreateThread(nullptr, 0, thread_proc, this, 0, nullptr);
    if (!thread) {
      workerAlive.store(false, std::memory_order_release);
      if (pinnedModule) {
        FreeLibrary(pinnedModule);
        pinnedModule = nullptr;
      }
      CloseHandle(workerEvent);
      workerEvent = nullptr;
      CloseHandle(wakeEvent);
      wakeEvent = nullptr;
    }
  }

  void submit(int xinputSlot, uint16_t left, uint16_t right) {
    if (!thread || !wakeEvent) return;
    ++seq;
    desired.store(pack(xinputSlot, left, right, seq), std::memory_order_release);
    SetEvent(wakeEvent);
  }

  bool take_first_error(int& outSlot, uint32_t& outErr) {
    uint32_t err = firstErrCode.exchange(0, std::memory_order_acq_rel);
    if (!err) return false;
    outSlot = firstErrSlot.load(std::memory_order_acquire);
    outErr = err;
    return true;
  }

  void shutdown(bool processExiting = false) {
    if (!thread) return;
    stopFlag.store(true, std::memory_order_release);
    if (wakeEvent) {
      SetEvent(wakeEvent);
      CloseHandle(wakeEvent);
      wakeEvent = nullptr;
    }
    // When unloading dynamically, wait briefly; if XInputSetState is blocked,
    // pinnedModule keeps this DLL mapped, workerAlive blocks any concurrent restart,
    // and thread_proc closes its own duplicated workerEvent handle and calls
    // FreeLibraryAndExitThread upon return.
    if (!processExiting) {
      WaitForSingleObject(thread, 150);
    }
    CloseHandle(thread);
    thread = nullptr;
  }
};
#endif

}  // namespace iwpad_rumble
