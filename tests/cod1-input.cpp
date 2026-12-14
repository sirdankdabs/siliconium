#include "../kit/patches/iw-pad-cod1-input.hpp"
#include "../kit/tools/cod1-mp-look.h"
#include <cassert>

static void multiplayer() {
    auto profile = cod1_mp_profile(" 0.2 2363.63636 818.181818 818.181818 500");
    assert(cod1_mp_profile("foo").deadzone == .2);
    assert(cod1_mp_profile("1 0 0 0 0").yaw > 2300);
    assert(cod1_mp_profile("0 1 2 NaN 3").pitch > 800);
    // COD1Plus can poll twice per frame. A late poll must only add the
    // elapsed fraction, even if the same stick packet is still current.
    for (int hz : {30, 60, 120, 144, 250, 500}) {
        Cod1MPLook state{};
        int x, y, total = 0;
        cod1_mp_look(&state, &profile, 1, 0, 0, 0, &x, &y);
        for (int i = 0; i < hz; ++i) {
            for (double fraction : {.9, .1, 0.}) {
                cod1_mp_look(&state, &profile, 1, 0, 0, fraction/hz, &x, &y);
                total += x;
                assert(y == 0 && (fraction != 0 || x == 0));
            }
        }
        assert(std::abs(total * .11 - 260) <= .111);
    }
    for (int hz : {30, 60, 90, 125, 160, 240, 250, 500, 1000}) {
        for (double stick : {0., .19, .20, .21, .25, .50, .75, 1., 1.1}) {
            for (int ads : {0, 1}) {
                Cod1MPLook state{};
                int x, y, sx = 0, sy = 0;
                // Two perpendicular components, including a diagonal beyond the unit circle.
                cod1_mp_look(&state, &profile, .6 * stick, .8 * stick, ads, 0, &x, &y);
                for (int i = 0; i < hz; i++) {
                    cod1_mp_look(&state, &profile, .6 * stick, .8 * stick, ads, 1.0/hz, &x, &y);
                    sx += x;
                    sy += y;
                }
                const double scaled = std::clamp((stick - .2)/.8, 0., 1.);
                const double response = scaled * cod1_input::response(scaled);
                // MP rounds to whole mouse counts. Compare both axes to Campaign.
                assert(std::abs(sx * .11 - .6 * response * (ads ? 90 : 260)) <= .111);
                assert(std::abs(sy * .11 + .8 * response * (ads ? 55 : 90)) <= .111);
            }
        }
    }
    Cod1MPLook state{};
    int x, y;
    cod1_mp_look(&state, &profile, 1, 0, 0, .033, &x, &y);
    assert(x == 9 && y == 0);
    cod1_mp_look(&state, &profile, -1, 0, 0, .004, &x, &y);
    assert(x == -9 && y == 0);
    cod1_mp_look(&state, &profile, 1, 0, 0, 2.5, &x, &y);
    assert(x == 9);
    cod1_mp_look(&state, &profile, 0, 0, 0, .004, &x, &y);
    assert(!state.moving && !x && !y && state.remainder_x == 0);
    auto inverted = cod1_mp_profile(".1 2500 -1000 800 -500");
    cod1_mp_look(&state, &inverted, 0, 1, 0, .004, &x, &y);
    assert(x == 0 && y == 4);
}

int main() {
    using namespace cod1_input;
    multiplayer();
    assert(navigate(neutral, 0, 0, 0, 0, false) == neutral);
    assert(navigate(neutral, 0, .6, 0, 0, false) == up);
    assert(navigate(up, .5, .48, 0, 0, false) == up);
    assert(navigate(up, 0, .36, 0, 0, false) == up);
    assert(navigate(up, 0, .25, 0, 0, false) == neutral);
    assert(navigate(up, 0, -.9, 0, 0, false) == down);
    assert(navigate(neutral, 0, 0, -.8, -.7, false) == left);
    assert(navigate(neutral, .2, .1, 1, .4, false) == right);
    assert(navigate(right, 0, 0, 1, 0, true) == neutral);
    assert(response(1) == 1 && response(.25f) > .8f);
    for (int hz : {30, 60, 90, 120, 144, 165, 240, 250, 1000, 2000}) {
        LookClock clock;
        constexpr int64_t frequency = 10000000;
        clock.seconds(frequency, frequency, 0);
        double total = 0;
        for (int i = 1; i <= hz; ++i) {
            int64_t now = frequency + i * frequency / hz;
            float dt = clock.seconds(now, frequency, 0);
            assert(dt > 0 && dt <= .05f);
            assert(clock.seconds(now, frequency, 8) == 0);
            total += dt * .5 * response(.5f) * 260;
        }
        assert(std::abs(total - 117.) < .001);
        assert(clock.seconds(9 * frequency, frequency, 9000) <= .034f);
        assert(clock.seconds(0, 0, 8) > .007f);
    }
}
