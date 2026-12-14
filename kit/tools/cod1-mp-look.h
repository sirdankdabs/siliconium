/* CoDMP.exe (original and COD1Plus) receives relative mouse motion.
   Keep the conversion independent of Windows so it can be replayed in tests. */
#ifndef SIL_COD1_MP_LOOK_H
#define SIL_COD1_MP_LOOK_H
#include <math.h>
#include <stdlib.h>
#include "../patches/iw-pad-cod1-look.h"

typedef struct {
    double deadzone, yaw, pitch, yaw_ads, pitch_ads;
} Cod1MPProfile;

typedef struct {
    double remainder_x, remainder_y;
    int moving;
} Cod1MPLook;

/* The launcher converts Campaign's rates to signed MP mouse counts/second.
   Fall back to the stock 5 x 0.022 degrees/count when no profile exists. */
static inline Cod1MPProfile cod1_mp_profile(const char *args)
{
    const Cod1MPProfile defaults = {0.2, 260/.11, 90/.11, 90/.11, 55/.11};
    double v[5];
    for (int i = 0; i < 5; i++) {
        char *end;
        v[i] = strtod(args, &end);
        if (end == args || !isfinite(v[i])) return defaults;
        args = end;
    }
    if (v[0] < 0 || v[0] > 0.9) return defaults;
    /* Bound extreme mouse scale combinations to avoid pointer jumps. */
    for (int i = 1; i < 5; i++) v[i] = fmax(-30000, fmin(30000, v[i]));
    Cod1MPProfile profile = {v[0], v[1], v[2], v[3], v[4]};
    return profile;
}

static inline int cod1_mp_counts(double delta, double *remainder)
{
    if (delta == 0 || delta * (*remainder) < 0) *remainder = 0;
    double total = delta + *remainder;
    int counts = (int)total;
    *remainder = total - counts;
    return counts;
}

/* Same normalized XInput axes, radial deadzone and response as IW-Pad
   CoD1 SP. The MP game handles the zoom and FOV change itself. */
static inline void cod1_mp_look(Cod1MPLook *state, const Cod1MPProfile *profile,
                                double x, double y, int ads, double elapsed, int *dx, int *dy)
{
    const double dead = profile->deadzone, sample = 0.004;
    const double radius = sqrt(x * x + y * y);
    *dx = *dy = 0;
    if (radius <= dead) {
        state->moving = 0;
        state->remainder_x = state->remainder_y = 0;
        return;
    }
    /* Don't attribute time spent idle or suspended to the new direction. */
    if (elapsed < 0 || elapsed > 0.1) elapsed = sample;
    if (!state->moving) elapsed = fmin(elapsed, sample);
    state->moving = 1;
    if (elapsed == 0) return;
    const double t = fmin(1.0, (radius - dead) / (1.0 - dead));
    const double speed = t * cod1_look_response((float)t);
    const double distance = speed * fmin(elapsed, 0.05) / radius;
    const double yaw = ads ? profile->yaw_ads : profile->yaw;
    const double pitch = ads ? profile->pitch_ads : profile->pitch;
    *dx = cod1_mp_counts( x * distance * yaw, &state->remainder_x);
    *dy = cod1_mp_counts(-y * distance * pitch, &state->remainder_y);
}
#endif
