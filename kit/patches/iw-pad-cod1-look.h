/* Shared by Siliconium's IW-Pad Campaign build and CoD1 MP input reader.
 * The magnitude supplied here has already passed the radial deadzone and is in [0, 1]. */
#ifndef SIL_IWPAD_COD1_LOOK_H
#define SIL_IWPAD_COD1_LOOK_H

static inline float cod1_look_response(float magnitude)
{
    return .8f + .2f * magnitude;
}

#endif
