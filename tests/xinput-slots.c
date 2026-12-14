/* Optional Wine controller check. Build for i686 and x86_64 with MinGW.
 * Connect one controller before starting Wine. Each DLL should see one
 * slot, ordinarily 0. Never emit device identifiers or button values. */
#include <windows.h>
#include <xinput.h>
#include <stdio.h>

typedef DWORD (WINAPI *GetState)(DWORD, XINPUT_STATE *);

int main(void)
{
    const char *names[] = { "xinput1_4.dll", "xinput1_3.dll", "xinput9_1_0.dll" };
    int failed = 0;
    for (unsigned k = 0; k < sizeof(names) / sizeof(names[0]); k++) {
        HMODULE dll = LoadLibraryA(names[k]);
        GetState get = dll ? (GetState)(void *)GetProcAddress(dll, "XInputGetState") : NULL;
        printf("%u-bit %s", (unsigned)sizeof(void *) * 8, names[k]);
        unsigned count = 0;
        if (!get) printf(" unavailable");
        else {
            for (DWORD slot = 0; slot < XUSER_MAX_COUNT; slot++) {
                XINPUT_STATE state;
                if (get(slot, &state) == ERROR_SUCCESS) {
                    printf(" slot=%lu", slot);
                    count++;
                }
            }
        }
        printf(" connected=%u\n", count);
        if (dll) FreeLibrary(dll);
        if (count != 1) failed = 1;
    }
    return failed;
}
