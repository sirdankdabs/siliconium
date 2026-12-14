/* CoDMP polls and recenters the cursor, sometimes twice a frame. Share the
 * current physical stick with WineMetalGL, which already converts those reads
 * to game coordinates. No desktop pointer movement or queued mouse events. */
#ifndef SIL_COD1_MP_STICK_H
#define SIL_COD1_MP_STICK_H
#include "cod1-mp-look.h"
#include <windows.h>

typedef struct {
    Cod1MPProfile profile;          /* immutable after ready */
    volatile LONG ready, reading;
    volatile LONG axes, ads, updated;
} Cod1MPStick;

static inline Cod1MPStick *cod1_mp_map(const char *name, const Cod1MPProfile *profile, HANDLE *owner)
{
    HANDLE file;
    if (profile) {
        file = CreateFileMappingA(INVALID_HANDLE_VALUE, NULL, PAGE_READWRITE,
                                  0, sizeof(Cod1MPStick), name);
        if (file && GetLastError() == ERROR_ALREADY_EXISTS) {
            CloseHandle(file);
            return NULL;
        }
    } else {
        file = OpenFileMappingA(FILE_MAP_WRITE, FALSE, name);
    }
    if (!file) return NULL;
    Cod1MPStick *stick = MapViewOfFile(file, FILE_MAP_WRITE, 0, 0, sizeof(*stick));
    /* Keep the name alive until the mapper exits, including during startup. */
    if (stick && owner) *owner = file;
    else CloseHandle(file);
    if (stick && profile) {
        stick->profile = *profile;
        InterlockedExchange(&stick->ready, 1);
    }
    return stick;
}

static inline void cod1_mp_publish(Cod1MPStick *stick, SHORT x, SHORT y, int ads)
{
    InterlockedExchange(&stick->axes, MAKELONG(x, y));
    InterlockedExchange(&stick->ads, ads);
    InterlockedExchange(&stick->updated, GetTickCount());
}

typedef struct {
    Cod1MPLook look;
    LARGE_INTEGER frequency, last;
} Cod1MPClock;

static inline void cod1_mp_read(Cod1MPClock *clock, Cod1MPStick *stick, BOOL focused, POINT *point)
{
    if (!InterlockedCompareExchange(&stick->ready, 0, 0)) return;
    if (!stick->reading) InterlockedExchange(&stick->reading, 1);
    if (!focused || GetTickCount() - (DWORD)stick->updated > 100) {
        clock->look = (Cod1MPLook){0};
        clock->last.QuadPart = 0;
        return;
    }
    LARGE_INTEGER now;
    if (!clock->frequency.QuadPart) QueryPerformanceFrequency(&clock->frequency);
    if (!clock->frequency.QuadPart || !QueryPerformanceCounter(&now)) return;
    /* Like IW-Pad's LookClock, use the time between actual game reads.
       cod1_mp_look clamps long frames. Discard time away from the game. */
    double dt = (double)(now.QuadPart - clock->last.QuadPart) / clock->frequency.QuadPart;
    if (!clock->last.QuadPart || dt < 0 || dt > .1) dt = 0;
    clock->last = now;
    LONG axes = stick->axes;
    int dx, dy;
    cod1_mp_look(&clock->look, &stick->profile, (SHORT)LOWORD(axes) / 32767.0,
                 (SHORT)HIWORD(axes) / 32767.0, stick->ads, dt, &dx, &dy);
    point->x += dx;
    point->y += dy;
}
#endif
