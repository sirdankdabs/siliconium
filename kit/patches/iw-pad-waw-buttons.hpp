// SPDX-License-Identifier: GPL-3.0-only
// Included after IW-Pad's key definitions and command queue.
#pragma once
namespace waw_buttons {
static_assert(std::size(kDefaultBinds) == START);

inline const char* assigned(int button) {
  const char* value = binding_of(pad_key(button));
  return value && *value ? value : nullptr;
}

inline const char* prompt(int button) {
  auto value = assigned(button);
  return value || button >= START ? value : kDefaultBinds[button];
}

// WaW can run unbindall after IW-Pad's first event loop, and again on
// profile changes. Read the engine's actual table, including partial layouts.
struct Bindings {
  unsigned last = 0, interval = 0;
  bool verified = false;
  void check(unsigned now, bool enabled) {
    if (!enabled) { interval = 0; return; }
    if (now - last < interval) return;
    last = now;
    int missing = 0;
    for (int b = 0; b < START; ++b) {
      if (assigned(b)) continue;
      ++missing;
      char command[96];
      snprintf(command, sizeof command, "bind %s \"%s\"\n", kPadKeyName[b], kDefaultBinds[b]);
      cbuf(command);
      if (b == RT || b == LT || b == B) {
        if (waw_has_secondary(pad_key(b))) continue;
        const char* action = b == RT ? "+gas" : b == LT ? "+reverse" : "+handbrake";
        snprintf(command, sizeof command, "bind2 %s \"%s\"\n", kPadKeyName[b], action);
        cbuf(command);
      }
    }
    if (missing) {
      if (verified || !interval) logmsg("WaW: restoring %d missing controller bindings", missing);
      // Back off while the engine cannot accept binds, e.g. during loading.
      interval = verified || !interval ? 250 : interval < 4000 ? interval * 2 : 4000;
    } else {
      if (!verified) logmsg("WaW: controller bindings verified");
      interval = 500;
    }
    verified = !missing;
  }
};

// A press can precede the engine processing the queued bind commands.
// Pair its release with the same action even if a profile just loaded.
// Bound keys, menu navigation and Start use normal engine events.
struct Buttons {
  bool direct[START]{};
  bool dispatch(int button, int key, bool down, int time) {
    if (button >= START || key != pad_key(button)) return false;
    if (down) direct[button] = !assigned(button);
    if (!direct[button]) return false;
    if (!down) direct[button] = false;
    const char* action = kDefaultBinds[button];
    char command[96];
    if (*action == '+')
      snprintf(command, sizeof command, "%c%s %d %d\n", down ? '+' : '-', action + 1, key, time);
    else if (down)
      snprintf(command, sizeof command, "%s\n", action);
    else
      return true;
    cbuf(command);
    return true;
  }
};
} // namespace waw_buttons
