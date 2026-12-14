// Read-only Win32 half of the Steam window diagnostic. Use the same prefix.
// No titles, command lines, screenshots, activation or window messages.
#define _WIN32_WINNT 0x0601
#include <windows.h>
#include <stdio.h>
#include <wchar.h>

static const char *program(DWORD pid) {
    wchar_t path[2048];
    DWORD len = ARRAYSIZE(path);
    HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
    if (!process) return NULL;
    BOOL ok = QueryFullProcessImageNameW(process, 0, path, &len);
    CloseHandle(process);
    if (!ok) return NULL;
    const wchar_t *base = wcsrchr(path, L'\\');
    base = base ? base + 1 : path;
    if (!_wcsicmp(base, L"steam.exe")) return "steam.exe";
    if (!_wcsicmp(base, L"steamwebhelper.exe")) return "steamwebhelper.exe";
    if (!_wcsicmp(base, L"explorer.exe")) return "explorer.exe";
    if (!_wcsicmp(base, L"steamservice.exe")) return "steamservice.exe";
    return NULL;
}

static BOOL CALLBACK inspect(HWND w, LPARAM context) {
    DWORD pid = 0;
    RECT r;
    (void)context;
    GetWindowThreadProcessId(w, &pid);
    const char *name = program(pid);
    if (!name || !GetWindowRect(w, &r)) return TRUE;
    char cls[128] = {0};
    GetClassNameA(w, cls, sizeof(cls));
    const char *kind = !strncmp(cls, "Chrome_WidgetWin", 16) ? "Chrome" :
                       !strncmp(cls, "vgui", 4) ? "VGUI" :
                       !strncmp(cls, "Steam", 5) ? "Steam" : "other";
    printf("%s pid=%lu id=%p owner=%p class=%s/%lu front=%d visible=%d iconic=%d rect=%ld,%ld,%ld,%ld\n",
           name, pid, (void *)w, (void *)GetWindow(w, GW_OWNER), kind,
           (unsigned long)GetClassLongPtrW(w, GCW_ATOM), w == GetForegroundWindow(),
           IsWindowVisible(w), IsIconic(w), r.left, r.top, r.right-r.left, r.bottom-r.top);
    return TRUE;
}

int main(int argc, char **argv) {
    int seconds = argc == 2 ? atoi(argv[1]) : 45;
    if (seconds < 1 || seconds > 180) return 2;
    ULONGLONG until = GetTickCount64() + 1000ULL * seconds;
    do {
        FILETIME t;
        ULARGE_INTEGER now;
        GetSystemTimeAsFileTime(&t);
        now.LowPart = t.dwLowDateTime;
        now.HighPart = t.dwHighDateTime;
        printf("%llu Win32\n", now.QuadPart / 10000ULL - 11644473600000ULL);
        if (!EnumWindows(inspect, 0)) return 1;
        fflush(stdout);
        Sleep(250);
    } while (GetTickCount64() < until);
    return 0;
}
