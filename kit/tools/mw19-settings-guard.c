/* Answer only the English IW8 hardware-change question in this Wine prefix.
 * Usage: mw19-settings-guard.exe (mw19 | iw8mod | iw8mod144 | iw8x) [seconds, 1..120]
 * Build: x86_64-w64-mingw32-gcc -std=c11 -Wall -Wextra -Werror -Os -s -mwindows -Wl,--no-insert-timestamp \
 *        -o mw19-settings-guard.exe mw19-settings-guard.c -luser32
 */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdio.h>
#include <string.h>
#include <wchar.h>

#define LOG(...) do { fprintf(stderr, "[mw19-settings-guard] " __VA_ARGS__); fflush(stderr); } while (0)

static const WCHAR question[] = L"Set Optimal Settings?";
static const WCHAR body_text[] =
    L"Your computer appears to have changed since the last time you ran Call of Duty\u00ae: Modern Warfare\u00ae. "
    L"Would you like the game to configure itself optimally for your new hardware? "
    L"This is recommended for most people. "
    L"It will change your system settings but not your controls.";

struct watch {
    const WCHAR *image;
    int match_leaf;
    ULONGLONG deadline;
    HWND rejected;
    int sent;
};

struct controls {
    HWND dialog, yes, no, body;
    DWORD pid, tid;
    BOOL invalid;
};

static BOOL same_owner(HWND window, const struct controls *c)
{
    DWORD pid = 0;
    return GetWindowThreadProcessId(window, &pid) == c->tid && pid == c->pid;
}

/* GetWindowText does not reliably return control text across processes.
 * Bound each WM_GETTEXT wait and reject missing or truncated strings. */
static BOOL read_control(HWND window, WCHAR *text, UINT size)
{
    DWORD_PTR count = 0;
    text[0] = 0;
    if (!SendMessageTimeoutW(window, WM_GETTEXT, size, (LPARAM)text,
                             SMTO_BLOCK | SMTO_ABORTIFHUNG, 150, &count) ||
        !count || count >= size - 1)
        return FALSE;
    text[count] = 0;
    return TRUE;
}

static BOOL is_question(HWND window)
{
    WCHAR cls[32], title[128];
    return IsWindowVisible(window) && IsWindowEnabled(window) &&
           GetClassNameW(window, cls, ARRAYSIZE(cls)) && !wcscmp(cls, L"#32770") &&
           GetWindowTextW(window, title, ARRAYSIZE(title)) && !wcscmp(title, question);
}

static BOOL CALLBACK inspect_child(HWND child, LPARAM param)
{
    struct controls *c = (struct controls *)param;
    WCHAR cls[32], text[2048];
    if (!IsWindowVisible(child)) return TRUE;
    if (GetParent(child) != c->dialog || !same_owner(child, c) ||
        !GetClassNameW(child, cls, ARRAYSIZE(cls))) goto reject;

    if (!_wcsicmp(cls, L"Button")) {
        int id = GetDlgCtrlID(child);
        if (!IsWindowEnabled(child) || !read_control(child, text, 32)) goto reject;
        if (id == IDYES && !c->yes && (!wcscmp(text, L"&Yes") || !wcscmp(text, L"Yes")))
            c->yes = child;
        else if (id == IDNO && !c->no && (!wcscmp(text, L"&No") || !wcscmp(text, L"No")))
            c->no = child;
        else goto reject;
    } else if (!_wcsicmp(cls, L"Static")) {
        if ((GetWindowLongW(child, GWL_STYLE) & SS_TYPEMASK) == SS_ICON) return TRUE;
        if (c->body || GetDlgCtrlID(child) != 65535 || !read_control(child, text, ARRAYSIZE(text))) goto reject;
        /* Normalize line wrapping only. All four sentences must match. */
        WCHAR *dest = text;
        for (WCHAR *src = text; *src; ++src) {
            if (wcschr(L" \t\r\n", *src)) {
                if (dest != text && dest[-1] != L' ') *dest++ = L' ';
            } else *dest++ = *src;
        }
        if (dest != text && dest[-1] == L' ') --dest;
        *dest = 0;
        if (wcscmp(text, body_text)) goto reject;
        c->body = child;
    } else goto reject;
    return TRUE;

reject:
    c->invalid = TRUE;
    return FALSE;
}

static BOOL matches(struct controls *c)
{
    EnumChildWindows(c->dialog, inspect_child, (LPARAM)c);
    return !c->invalid && c->yes && c->no && c->body &&
           GetDlgItem(c->dialog, IDYES) == c->yes && GetDlgItem(c->dialog, IDNO) == c->no &&
           same_owner(c->dialog, c) && is_question(c->dialog);
}

static BOOL CALLBACK inspect_window(HWND dialog, LPARAM param)
{
    struct watch *watch = (struct watch *)param;
    if (GetTickCount64() >= watch->deadline) return FALSE;
    if (!is_question(dialog)) return TRUE;

    struct controls first = { .dialog = dialog };
    first.tid = GetWindowThreadProcessId(dialog, &first.pid);
    if (!first.tid || !first.pid) return TRUE;
    HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE, FALSE, first.pid);
    if (!process) return TRUE;
    WCHAR image[MAX_PATH];
    DWORD size = ARRAYSIZE(image);
    BOOL img_match = FALSE;
    if (QueryFullProcessImageNameW(process, 0, image, &size) && size) {
        if (watch->match_leaf) {
            const WCHAR *leaf = wcsrchr(image, L'\\');
            leaf = leaf ? leaf + 1 : image;
            img_match = (!_wcsicmp(leaf, L"game_dx12_ship_replay.exe") ||
                         !_wcsicmp(leaf, L"ModernWarfare.exe"));
        } else {
            img_match = !_wcsicmp(image, watch->image);
        }
    }
    if (img_match) {
        /* Hold the process handle and re-read the dialog before sending a
         * single synchronous command. Never queue input for a later popup. */
        struct controls check = first;
        if (matches(&first) && matches(&check) && first.yes == check.yes &&
            first.no == check.no && first.body == check.body &&
            WaitForSingleObject(process, 0) == WAIT_TIMEOUT && GetTickCount64() < watch->deadline) {
            DWORD_PTR result;
            SetLastError(0);
            if (SendMessageTimeoutW(dialog, WM_COMMAND, MAKEWPARAM(IDNO, BN_CLICKED),
                                    (LPARAM)check.no, SMTO_BLOCK | SMTO_ABORTIFHUNG, 750, &result)) {
                watch->sent = 1;
                LOG("pid=%lu matched Set Optimal Settings? and sent IDNO\n", first.pid);
            } else {
                watch->sent = -1; /* Delivery may be ambiguous. Do not retry. */
                LOG("pid=%lu IDNO delivery failed error=%lu\n", first.pid, GetLastError());
            }
        } else if (watch->rejected != dialog) {
            watch->rejected = dialog;
            LOG("pid=%lu unverified controls or text, leaving dialog untouched\n", first.pid);
        }
    }
    CloseHandle(process);
    return !watch->sent;
}

int main(int argc, char **argv)
{
    struct watch watch = {0};
    unsigned seconds = 120;
    if (argc != 2 && argc != 3) goto usage;
    if (!strcmp(argv[1], "mw19")) watch.image = L"C:\\mw2019\\ModernWarfare.exe";
    else if (!strcmp(argv[1], "iw8mod") || !strcmp(argv[1], "iw8mod144")) {
        watch.image = L"C:\\iw8mod\\ModernWarfare.exe";
        /* A cold Verdansk launch can spend several minutes before the first window. */
        if (!strcmp(argv[1], "iw8mod144")) seconds = 900;
    } else if (!strcmp(argv[1], "iw8x")) {
        watch.match_leaf = 1;
        /* Cold IW8x shader prewarm can take several minutes before the main window. */
        seconds = 900;
    }
    else goto usage;
    if (argc == 3) {
        seconds = 0;
        for (const char *p = argv[2]; *p; ++p) {
            if (*p < '0' || *p > '9' || p - argv[2] >= 3) goto usage;
            seconds = seconds * 10 + (unsigned)(*p - '0');
        }
        if (!seconds || seconds > 120) goto usage;
    }
    watch.deadline = GetTickCount64() + 1000 * seconds;
    LOG("watching %s for up to %u seconds\n", argv[1], seconds);
    while (GetTickCount64() < watch.deadline) {
        EnumWindows(inspect_window, (LPARAM)&watch);
        if (watch.sent) return watch.sent < 0 ? 1 : 0;
        Sleep(seconds > 120 ? 200 : 50);
    }
    LOG("no matching dialog before timeout\n");
    return 0;

usage:
    LOG("usage: mw19-settings-guard.exe (mw19 | iw8mod | iw8mod144 | iw8x) [seconds, 1..120]\n");
    return 2;
}
