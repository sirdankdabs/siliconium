// SPDX-License-Identifier: GPL-3.0-only
// Universal continuous per-button binding guard and unbound-button direct
// dispatch fallback for all IW-Pad titles (MW2 x64/x86/iw4x-sp, MW3 x64/x86/
// iw5-mod, CoD1, UO, CoD2). Kept free of Windows APIs for offline unit tests.
#pragma once
#include <cstdint>
#include <cstdio>

namespace iwpad_binds {

inline bool has_binding(const char* value) {
  return value && *value != '\0';
}

// Periodically verifies every controller button individually (0..buttonCount-1).
// Restores unbound buttons and updates stale stock-layout binds when the active
// button layout changes, while leaving custom player rebinds intact.
struct BindGuard {
  uint32_t lastCheck = 0;
  uint32_t interval = 0;
  bool verified = false;
  bool wasEnabled = false;
  bool everLoggedRestore = false;

  template <class BindingFn, class KeyNameFn, class DefaultBindFn, class CbufFn,
            class LogRestoreFn, class LogVerifiedFn, class IsManagedFn, class StrEqFn>
  int check(uint32_t now, bool enabled, bool reconnected, int buttonCount,
            BindingFn&& bindingOf, KeyNameFn&& keyName, DefaultBindFn&& defaultBind,
            CbufFn&& queueCmd, LogRestoreFn&& logRestore, LogVerifiedFn&& logVerified,
            IsManagedFn&& isManaged, StrEqFn&& strEq) {
    if (!enabled) {
      interval = 0;
      wasEnabled = false;
      return 0;
    }
    if (!wasEnabled || reconnected) {
      interval = 0;
      wasEnabled = true;
    }
    if (interval != 0 && int32_t(now - lastCheck) < int32_t(interval)) return 0;
    lastCheck = now;

    int missing = 0;
    for (int b = 0; b < buttonCount; ++b) {
      const char* cur = bindingOf(b);
      const char* want = defaultBind(b);
      if (!want || !*want) continue;
      const bool unbound = !has_binding(cur);
      const bool staleLayout = !unbound && isManaged(b, cur) && !strEq(cur, want);
      if (!unbound && !staleLayout) continue;
      ++missing;
      char cmd[96];
      std::snprintf(cmd, sizeof cmd, "bind %s \"%s\"\n", keyName(b), want);
      queueCmd(cmd);
    }

    if (missing > 0) {
      if (verified || !everLoggedRestore) {
        logRestore(missing);
        everLoggedRestore = true;
      }
      interval = (verified || interval == 0) ? 250u : (interval < 4000u ? interval * 2u : 4000u);
      verified = false;
    } else {
      if (!verified) logVerified();
      verified = true;
      interval = 500u;
    }
    return missing;
  }

  template <class BindingFn, class KeyNameFn, class DefaultBindFn, class CbufFn,
            class LogRestoreFn, class LogVerifiedFn>
  int check(uint32_t now, bool enabled, bool reconnected, int buttonCount,
            BindingFn&& bindingOf, KeyNameFn&& keyName, DefaultBindFn&& defaultBind,
            CbufFn&& queueCmd, LogRestoreFn&& logRestore, LogVerifiedFn&& logVerified) {
    return check(
        now, enabled, reconnected, buttonCount,
        bindingOf, keyName, defaultBind, queueCmd, logRestore, logVerified,
        [](int, const char*) { return false; },
        [](const char*, const char*) { return true; });
  }
};

// Direct command fallback for gameplay presses arriving after `unbindall` and
// before the engine executes queued `bind` commands. Pairs each press with its
// matching release even if the bind finishes loading while the button is held.
template <int ButtonCount>
struct DirectButtons {
  bool direct[ButtonCount]{};
  const char* directAction[ButtonCount]{};

  template <class PadKeyFn, class BindingFn, class DefaultBindFn, class CbufFn>
  bool dispatch(int button, int key, bool down, int time,
                PadKeyFn&& padKey, BindingFn&& bindingOf,
                DefaultBindFn&& defaultBind, CbufFn&& queueCmd) {
    if (button < 0 || button >= ButtonCount || key != padKey(button)) return false;
    if (down) {
      direct[button] = !has_binding(bindingOf(key));
      directAction[button] = direct[button] ? defaultBind(button) : nullptr;
    }
    if (!direct[button]) return false;
    const char* action = directAction[button] ? directAction[button] : defaultBind(button);
    if (!down) {
      direct[button] = false;
      directAction[button] = nullptr;
    }
    if (!action || !*action) return true;
    char cmd[96];
    if (*action == '+')
      std::snprintf(cmd, sizeof cmd, "%c%s %d %d\n", down ? '+' : '-', action + 1, key, time);
    else if (down)
      std::snprintf(cmd, sizeof cmd, "%s\n", action);
    else
      return true;
    queueCmd(cmd);
    return true;
  }
};

}  // namespace iwpad_binds
