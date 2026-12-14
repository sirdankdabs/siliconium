// SPDX-License-Identifier: GPL-3.0-only
// CoD1 SP only. Kept independent of Wine and the game for input replay tests.
#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>
#include "iw-pad-cod1-look.h"

namespace cod1_input {
enum Direction { neutral, up, down, left, right };

// Use one direction per press even with both sticks moving. A d-pad press
// takes priority. Separate engage/release thresholds avoid repeat chatter.
inline Direction navigate(Direction previous, float lx, float ly, float rx, float ry, bool dpad) {
    if (dpad) return neutral;
    const bool rightStick = rx * rx + ry * ry > lx * lx + ly * ly;
    const float x = rightStick ? rx : lx, y = rightStick ? ry : ly;
    if ((previous == up && y > .30f && std::fabs(x) < y + .15f) ||
        (previous == down && -y > .30f && std::fabs(x) < -y + .15f) ||
        (previous == left && -x > .30f && std::fabs(y) < -x + .15f) ||
        (previous == right && x > .30f && std::fabs(y) < x + .15f)) return previous;
    if (std::max(std::fabs(x), std::fabs(y)) < .48f) return neutral;
    if (std::fabs(y) >= std::fabs(x)) return y > 0 ? up : down;
    return x > 0 ? right : left;
}

// The caller has already applied a radial deadzone. Keep fine movement
// responsive and preserve full deflection and the player's sensitivity.
inline float response(float magnitude) {
    return cod1_look_response(std::clamp(magnitude, 0.f, 1.f));
}

struct LookClock {
    int64_t last = 0;
    float seconds(int64_t ticks, int64_t frequency, int engineMs) {
        const int64_t previous = last;
        last = ticks;
        if (frequency > 0 && previous > 0 && ticks >= previous) {
            const double elapsed = double(ticks - previous) / double(frequency);
            if (elapsed <= .1) return float(std::min(elapsed, .05));
        }
        // First frame, unavailable clock, or returning from a loading screen.
        return std::clamp(engineMs, 0, 33) * .001f;
    }
};
} // namespace cod1_input
