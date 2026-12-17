#!/bin/bash
# TEST_WINE_ENGINE=/path/to/standalone-engine bash tests/mw19-settings-guard.sh
# The PE named ModernWarfare.exe below is a synthetic, offscreen dialog fixture.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d /tmp/sil-guard.XXXXXXXX)
trap 'rm -rf "$tmp"' EXIT
cc=("${MINGW_CC:-x86_64-w64-mingw32-gcc}" -std=c11 -Wall -Wextra -Werror -Os -s -mwindows -Wl,--no-insert-timestamp)
"${cc[@]}" -o "$tmp/guard.exe" "$root/kit/tools/mw19-settings-guard.c" -luser32
payload="${KIT:-$root/kit}/payload/mw19/mw19-settings-guard.exe"
test -s "$payload"
if cmp -s "$payload" "$tmp/guard.exe"; then
  echo 'PASS bundled guard matches the source build byte for byte'
elif [ "${CHECK_GUARD_BUILD:-0}" = 1 ]; then
  echo 'Bundled guard differs from the source build' >&2
  exit 1
else
  echo 'Guard build differs (check compiler version). Testing the bundled executable.' >&2
fi
cat > "$tmp/dialog.c" <<'C'
#include <windows.h>
#include <stdio.h>
#include <string.h>

static const WCHAR title[] = L"Set Optimal Settings?";
static const WCHAR message[] =
    L"Your computer appears to have changed since the last time you ran Call of Duty\u00ae: Modern Warfare\u00ae.\r\n"
    L"Would you like the game to configure itself optimally for your new hardware?\r\n\r\n"
    L"This is recommended for most people.\r\n"
    L"It will change your system settings but not your controls.";
static WNDPROC original;
static int answer;

static LRESULT CALLBACK observe(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp)
{
    if (msg == WM_COMMAND) {
        answer = LOWORD(wp) == IDNO && HIWORD(wp) == BN_CLICKED &&
                 (HWND)lp == GetDlgItem(hwnd, IDNO) ? IDNO : -1;
        return 0;
    }
    return CallWindowProcW(original, hwnd, msg, wp, lp);
}

static HWND control(HWND dlg, LPCWSTR cls, LPCWSTR caption, int id)
{
    return CreateWindowExW(0, cls, caption, WS_CHILD | WS_VISIBLE, 1, 1, 6, 6, dlg,
                           (HMENU)(INT_PTR)id, GetModuleHandleW(NULL), NULL);
}

static int run(const char *test, int expect)
{
    answer = 0;
    HWND dlg = CreateWindowExW(WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW,
        !strcmp(test, "class") ? L"Static" : L"#32770",
        !strcmp(test, "title") ? L"Run In Safe Mode?" : title,
        WS_POPUP, -20000, -20000, 30, 30, NULL, NULL, GetModuleHandleW(NULL), NULL);
    if (!dlg) return 1;
    original = (WNDPROC)SetWindowLongPtrW(dlg, GWLP_WNDPROC, (LONG_PTR)observe);
    WCHAR edited[ARRAYSIZE(message)];
    wcscpy(edited, message);
    if (!strcmp(test, "game")) *wcsstr(edited, L"Modern Warfare") = L'X';
    if (!strcmp(test, "question")) *wcsstr(edited, L"optimally") = L'X';
    HWND body = control(dlg, L"Static", !strcmp(test, "text") ? L"Delete settings?" : edited, 65535);
    HWND yes = control(dlg, L"Button", L"&Yes", IDYES);
    HWND no = control(dlg, L"Button", !strcmp(test, "caption") ? L"&Yes" : L"&No",
                      !strcmp(test, "id") ? IDCANCEL : IDNO);
    if (!original || !body || !yes || !no) return 1;
    if (!strcmp(test, "disabled")) EnableWindow(no, FALSE);
    if (!strcmp(test, "extra") && !control(dlg, L"Button", L"Cancel", IDCANCEL)) return 1;
    ShowWindow(dlg, SW_SHOWNOACTIVATE);
    ULONGLONG until = GetTickCount64() + (expect ? 3500 : 300);
    MSG msg;
    while (!answer && GetTickCount64() < until) {
        while (PeekMessageW(&msg, NULL, 0, 0, PM_REMOVE)) DispatchMessageW(&msg);
        Sleep(5);
    }
    DestroyWindow(dlg);
    if (answer != expect) fprintf(stderr, "%s expected %d got %d\n", test, expect, answer);
    return answer != expect;
}

int main(int argc, char **argv)
{
    if (argc != 2) return 2;
    if (!strcmp(argv[1], "reject")) return run("other image", 0);
    const char *negative[] = {"class", "title", "text", "game", "question", "caption", "id", "disabled", "extra"};
    for (unsigned i = 0; i < ARRAYSIZE(negative); i++)
        if (run(negative[i], 0)) return 1;
    return run("exact match", IDNO);
}
C
"${cc[@]}" -o "$tmp/dialog.exe" "$tmp/dialog.c" -luser32
echo 'PASS compiled guard and synthetic Win32 dialogs'
if [ -z "${TEST_WINE_ENGINE:-}" ]; then
  echo 'SKIP synthetic Wine integration (set TEST_WINE_ENGINE to a standalone x86_64 Wine engine)'
  exit 0
fi

engine=$(cd "$TEST_WINE_ENGINE" && pwd)
wine="$engine/lib/wine/x86_64-unix/wine"
server="$engine/bin/wineserver"
[ -x "$wine" ] && [ -x "$server" ] || { echo 'Missing test Wine loader or wineserver' >&2; exit 1; }
mkdir -p "$tmp/home" "$tmp/tmp" "$tmp/prefix"
isolated() {
  env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$tmp/home" TMPDIR="$tmp/tmp/" \
    WINEPREFIX="$tmp/prefix" WINELOADER="$wine" WINESERVER="$server" WINEDEBUG=-all \
    WINEDLLPATH="$engine/lib/wine" WINEARCH=win64 WINEMSYNC=1 WINEESYNC=1 MVK_CONFIG_LOG_LEVEL=0 \
    WINEDLLOVERRIDES='winemenubuilder.exe=d;mscoree,mshtml=' "$@"
}
trap 'isolated "$server" -k >/dev/null 2>&1 || true; rm -rf "$tmp"' EXIT
cd "$tmp"
isolated "$server" -p90
isolated "$wine" wineboot --init </dev/null
drive="$tmp/prefix/drive_c"
mkdir -p "$drive/mw2019" "$drive/iw8mod"
cp "$payload" "$drive/guard.exe"
for dir in mw2019 iw8mod; do
  cp "$tmp/dialog.exe" "$drive/$dir/ModernWarfare.exe"
  cp "$tmp/dialog.exe" "$drive/$dir/Other.exe"
done
if isolated "$wine" 'C:\guard.exe' bogus; then exit 1; else [ "$?" = 2 ]; fi
if isolated "$wine" 'C:\guard.exe' iw8mod 121; then exit 1; else [ "$?" = 2 ]; fi
isolated "$wine" 'C:\guard.exe' mw19 1 >"$tmp/log" 2>&1
grep -q 'no matching dialog before timeout' "$tmp/log"
echo 'PASS argument validation and quiet timeout without a popup'
# Initialize Wine's desktop before timing cross-process checks. The first
# display-driver load on a freshly created prefix can take tens of seconds.
isolated "$wine" 'C:\mw2019\Other.exe' reject
for mode in mw19 iw8mod iw8mod144; do
  if [ "$mode" = mw19 ]; then active=mw2019; other=iw8mod; else active=iw8mod; other=mw2019; fi
  isolated "$wine" 'C:\guard.exe' "$mode" >"$tmp/log" 2>&1 &
  guard=$!
  for ((i=0; i<200; ++i)); do
    grep -Fq "watching $mode" "$tmp/log" && break
    sleep 0.05
  done
  grep -Fq "watching $mode" "$tmp/log" || { cat "$tmp/log" >&2; exit 1; }
  seconds=120
  if [ "$mode" = iw8mod144 ]; then seconds=900; fi
  grep -Fq "watching $mode for up to $seconds seconds" "$tmp/log"
  isolated "$wine" "C:\\$other\\ModernWarfare.exe" reject
  isolated "$wine" "C:\\$active\\Other.exe" reject
  isolated "$wine" "C:\\$active\\ModernWarfare.exe" match || { cat "$tmp/log" >&2; exit 1; }
  wait "$guard"
  [ "$(grep -c 'sent IDNO' "$tmp/log")" = 1 ]
  echo "PASS $mode ignored unrelated dialogs and sent IDNO only on the verified match"
done
