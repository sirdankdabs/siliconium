// SPDX-License-Identifier: GPL-3.0-only
// Included after IW-Pad's key definitions and command queue.
#pragma once
#include "iw-pad-layouts.hpp"

namespace waw_buttons {
static_assert(std::size(kDefaultBinds) == START);

inline const char* assigned(int button) {
  const char* value = binding_of(pad_key(button));
  return value && *value ? value : nullptr;
}

inline const char* expected_bind(int button,
                                 iwpad_layouts::ButtonLayout layout = iwpad_layouts::ButtonLayout::Default) {
  return iwpad_layouts::bind_for(kDefaultBinds, layout, button);
}

inline const char* prompt(int button,
                          iwpad_layouts::ButtonLayout layout = iwpad_layouts::ButtonLayout::Default) {
  auto value = assigned(button);
  return value || button >= START ? value : expected_bind(button, layout);
}

// WaW can run unbindall after IW-Pad's first event loop, and again on
// profile changes. Read the engine's actual table, including partial layouts,
// and reconcile stock-layout binds when the active ButtonLayout changes while
// preserving custom player binds.
struct Bindings {
  unsigned last = 0, interval = 0;
  bool verified = false;
  iwpad_layouts::ButtonLayout lastLayout = iwpad_layouts::ButtonLayout::Default;
  bool hasLastLayout = false;

  void check(unsigned now, bool enabled,
             iwpad_layouts::ButtonLayout layout = iwpad_layouts::ButtonLayout::Default) {
    if (!enabled) { interval = 0; return; }
    const bool layoutChanged = hasLastLayout && layout != lastLayout;
    if (layoutChanged) interval = 0;
    if (now - last < interval) return;
    last = now;
    lastLayout = layout;
    hasLastLayout = true;
    int missing = 0;
    for (int b = 0; b < START; ++b) {
      const char* cur = assigned(b);
      const char* want = expected_bind(b, layout);
      const bool staleLayout = cur && want &&
          iwpad_layouts::is_managed_bind(kDefaultBinds, b, cur) &&
          !iwpad_layouts::streq_ci(cur, want);
      if (!cur || staleLayout) {
        ++missing;
        char command[96];
        snprintf(command, sizeof command, "bind %s \"%s\"\n", kPadKeyName[b], want);
        cbuf(command);
      }
      const char* curSec = waw_secondary_of(pad_key(b));
      const char* wantSec = iwpad_layouts::waw_secondary_bind_for(layout, b);
      if (wantSec) {
        const bool staleSec = curSec && *curSec &&
            iwpad_layouts::is_managed_waw_secondary(b, curSec) &&
            !iwpad_layouts::streq_ci(curSec, wantSec);
        if (!curSec || !*curSec || staleSec) {
          ++missing;
          char command[96];
          snprintf(command, sizeof command, "bind2 %s \"%s\"\n", kPadKeyName[b], wantSec);
          cbuf(command);
        }
      } else if (curSec && *curSec &&
                 iwpad_layouts::is_managed_waw_secondary(b, curSec)) {
        ++missing;
        char command[96];
        snprintf(command, sizeof command, "bind2 %s \"\"\n", kPadKeyName[b]);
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
  const char* directAction[START]{};
  bool dispatch(int button, int key, bool down, int time,
                iwpad_layouts::ButtonLayout layout = iwpad_layouts::ButtonLayout::Default) {
    if (button >= START || key != pad_key(button)) return false;
    if (down) {
      direct[button] = !assigned(button);
      directAction[button] = direct[button] ? expected_bind(button, layout) : nullptr;
    }
    if (!direct[button]) return false;
    const char* action = directAction[button] ? directAction[button] : expected_bind(button, layout);
    if (!down) { direct[button] = false; directAction[button] = nullptr; }
    if (!action || !*action) return true;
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
