/* Windowless, offline Wine integration test. Compile as CoDMP.exe in an
 * isolated prefix with Siliconium's 32-bit WineMetalGL installed. No game,
 * keyboard/mouse events, controller or access to a saved profile needed. */
#include "../kit/tools/cod1-mp-stick.h"
#include <stdio.h>
#define CHECK(ok) do { if (!(ok)) { fprintf(stderr, "Failed line %d: %s (%lu)\n", __LINE__, #ok, GetLastError()); return 1; } } while (0)

int main(int argc, char **argv)
{
    const char *name = getenv("SIL_COD1_MP_STICK");
    CHECK(name && *name);
    Cod1MPProfile profile = cod1_mp_profile("0.2 2363.63636 818.181818 818.181818 500");
    HANDLE owner = NULL;
    Cod1MPStick *writer = cod1_mp_map(name, &profile, &owner);
    CHECK(writer && owner);
    CHECK(!cod1_mp_map(name, &profile, &owner));
    Cod1MPStick *reader = cod1_mp_map(name, NULL, NULL);
    CHECK(reader && reader->ready && !reader->reading);
    CHECK(LoadLibraryA("winemetalgl.dll"));
    POINT cursor;
    CHECK(GetCursorPos(&cursor));
    if (argc > 1 && !strcmp(argv[1], "unrelated")) {
        CHECK(!writer->reading);
        puts("Other executable ignored");
        return 0;
    }
    CHECK(writer->reading);
    puts("WineMetalGL received CoDMP cursor read");
    Cod1MPClock clock = {0};
    POINT p = {432, 987};
    for (int ads = 0; ads <= 1; ads++) {
        LARGE_INTEGER start, now;
        cod1_mp_publish(writer, 32767, 0, ads);
        cod1_mp_read(&clock, reader, FALSE, &p);
        CHECK(p.x == 432 && p.y == 987);
        QueryPerformanceCounter(&start);
        cod1_mp_read(&clock, reader, TRUE, &p);
        for (int i = 0; i < 125; i++) {
            Sleep(4);
            cod1_mp_publish(writer, 32767, 0, ads);
            cod1_mp_read(&clock, reader, TRUE, &p);
            cod1_mp_read(&clock, reader, TRUE, &p);
        }
        QueryPerformanceCounter(&now);
        const double seconds = (double)(now.QuadPart - start.QuadPart) / clock.frequency.QuadPart;
        const double rate = .11 * (p.x - 432) / seconds;
        printf("Two reads per tick, %s, %.2f degrees/s equivalent\n", ads ? "ADS" : "normal", rate);
        CHECK(fabs(rate - (ads ? 90 : 260)) < 1 && p.y == 987);
        LONG previous = p.x;
        cod1_mp_publish(writer, 0, 0, 0);
        cod1_mp_read(&clock, reader, TRUE, &p);
        CHECK(previous == p.x && !clock.look.moving);
        p.x = 432;
    }
    cod1_mp_publish(writer, -32768, 32767, 0);
    Sleep(5);
    cod1_mp_read(&clock, reader, TRUE, &p);
    CHECK(p.x < 432 && p.y < 987);
    Sleep(115);
    POINT before = p;
    cod1_mp_read(&clock, reader, TRUE, &p);
    CHECK(p.x == before.x && p.y == before.y && !clock.last.QuadPart);
    puts("Release, focus, signed diagonal and stale-sample checks passed");
    UnmapViewOfFile(reader);
    UnmapViewOfFile(writer);
    CloseHandle(owner);
    return 0;
}
