/* Siliconium: dwmapi.dll for Modern Warfare 2 Campaign Remastered via H2-Mod
 * (h2-mod.exe only: launch.sh installs it in Steam's prefix as
 * system32\dwmapi.dll beside the engine's own Wine dwmapi.dll copied as
 * dwmapi_wine.dll, and sets dwmapi=native for h2-mod.exe alone; every other
 * program keeps Wine's builtin dwmapi.dll).
 *
 * Root cause (diagnosed 2026-12-08 on Apple Silicon):
 * H2-Mod's motd component spawns a background HTTPS thread in post_start()
 * before entry_point() runs, while loader::load_tls() overwrites
 * h2-mod-tlsdll.dll's IMAGE_TLS_DIRECTORY with MW2CR.exe's Arxan-packed TLS
 * callback (0x140264b30). Under Rosetta 2, MW2CR.exe's Arxan unpacker
 * (0x151e59116) runs for ~15-25 s on the main thread; when motd's thread
 * finishes and detaches mid-unpack, Wine invokes 0x140264b30 on that thread
 * (DLL_THREAD_DETACH), re-entering 0x151e59116 concurrently, zeroing Arxan's
 * shared decryption state (0x151e5c232) and crashing the main thread with
 * 0xC0000005 at 0x180264B30.
 *
 * This DLL forwards every dwmapi export to dwmapi_wine.dll (h2-dwmapi.def)
 * and guards h2-mod-tlsdll.dll's AddressOfCallBacks so unrelated threads
 * never re-enter MW2CR.exe's packed TLS callback while 0x151e5a43c is still
 * encrypted (0xd36aa811). Once unpacked, every TLS callback runs normally.
 * Zero bytes of MW2CR.exe or h2-mod.exe are modified.
 *
 * Build: x86_64-w64-mingw32-gcc -shared -O2 -s -nostdlib -Wl,--entry,DllMain
 *   -o kit/payload/steam/h2-dwmapi.dll kit/tools/h2-dwmapi.c
 *   kit/tools/h2-dwmapi.def -lkernel32
 */
#include <windows.h>
#include <stdint.h>

typedef void (NTAPI *tls_cb_fn)(PVOID, DWORD, PVOID);
typedef HRESULT (WINAPI *setdesc_fn)(HANDLE, PCWSTR);

static tls_cb_fn orig_tls_cb;
static volatile LONG guard_installed;

static void NTAPI guarded_tls_cb(PVOID dll, DWORD reason, PVOID res)
{
    /* Skip re-entering MW2CR.exe's Arxan-packed TLS callback from background
     * h2-mod threads (such as motd::init_thread) before unpack completes. */
    if (reason != DLL_PROCESS_ATTACH &&
        orig_tls_cb == (tls_cb_fn)(uintptr_t)0x140264b30ULL &&
        *(volatile uint32_t *)(uintptr_t)0x151e5a43cULL == 0xd36aa811U)
    {
        return;
    }
    if (orig_tls_cb)
        orig_tls_cb(dll, reason, res);
}

static void *guarded_cbs[2] = { (void *)guarded_tls_cb, NULL };

static BOOL try_patch_tlsdll(void)
{
    HMODULE mod = GetModuleHandleA("h2-mod-tlsdll.dll");
    uint8_t *base;
    PIMAGE_DOS_HEADER dos;
    PIMAGE_NT_HEADERS nt;
    DWORD rva, old;
    PIMAGE_TLS_DIRECTORY tls;
    uintptr_t cb_table, cb_fn;

    if (!mod) return FALSE;
    base = (uint8_t *)mod;
    dos = (PIMAGE_DOS_HEADER)base;
    if (dos->e_magic != IMAGE_DOS_SIGNATURE) return FALSE;
    nt = (PIMAGE_NT_HEADERS)(base + dos->e_lfanew);
    if (nt->Signature != IMAGE_NT_SIGNATURE) return FALSE;
    rva = nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_TLS].VirtualAddress;
    if (!rva) return FALSE;
    tls = (PIMAGE_TLS_DIRECTORY)(base + rva);
    cb_table = (uintptr_t)tls->AddressOfCallBacks;

    /* Wait until h2-mod's loader::load_tls() copies MW2CR.exe's TLS directory
     * (pointing into MW2CR.exe's image at 0x140000000..0x152000000). */
    if (cb_table < 0x140000000ULL || cb_table >= 0x152000000ULL)
        return FALSE;

    cb_fn = *(volatile uintptr_t *)cb_table;
    if (!cb_fn) return FALSE;
    orig_tls_cb = (tls_cb_fn)cb_fn;

    if (!VirtualProtect(tls, sizeof(*tls), PAGE_READWRITE, &old))
        return FALSE;
    tls->AddressOfCallBacks = (ULONGLONG)(uintptr_t)guarded_cbs;
    VirtualProtect(tls, sizeof(*tls), old, &old);
    InterlockedExchange(&guard_installed, 1);
    return TRUE;
}

static DWORD WINAPI watcher(void *unused)
{
    int i;
    for (i = 0; i < 6000; i++)
    {
        if (try_patch_tlsdll())
            return 0;
        Sleep(i < 500 ? 1 : 5);
    }
    return 0;
}

BOOL WINAPI DllMain(HINSTANCE inst, DWORD reason, LPVOID reserved)
{
    if (reason == DLL_PROCESS_ATTACH)
    {
        HMODULE self;
        HANDLE t;
        setdesc_fn setdesc;
        DisableThreadLibraryCalls(inst);
        /* Keep this DLL pinned in memory because guarded_tls_cb stays
         * registered in h2-mod-tlsdll.dll's TLS callback table for the
         * lifetime of the process. */
        GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_PIN,
                           (LPCSTR)guarded_tls_cb, &self);
        setdesc = (setdesc_fn)GetProcAddress(GetModuleHandleA("kernel32.dll"), "SetThreadDescription");
        if ((t = CreateThread(NULL, 0, watcher, NULL, 0, NULL)))
        {
            if (setdesc) setdesc(t, L"sil-h2-tlsguard");
            CloseHandle(t);
        }
    }
    return TRUE;
}
