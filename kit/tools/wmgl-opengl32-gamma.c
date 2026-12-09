/*
 * Siliconium opengl32.dll forwarder for WineMetalGL (i386).
 *
 * All OpenGL / WGL exports forward directly to winemetalgl.dll via opengl32.def.
 * When SIL_WMGL_GAMMA_FILE is set, DllMain installs a 5-byte JMP hook on
 * gdi32.dll!SetDeviceGammaRamp and GetDeviceGammaRamp so Call of Duty (1 / UO)
 * keeps full in-game overbright lighting and live r_gamma adjustment through
 * WineMetalGL's GPU present LUT shader without ever modifying macOS display gamma.
 */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdint.h>

#define SIL_GAMMA_MAGIC 0x53474C31u /* "SGL1" */

typedef struct {
    uint32_t magic;
    uint32_t gen;
    uint32_t nonIdentity;
    uint32_t pad;
    uint16_t ramp[3][256];
} SilGammaShm;

static CRITICAL_SECTION g_gammaCS;
static BOOL g_gammaHooked = FALSE;
static BOOL g_gammaSet = FALSE;
static uint32_t g_gammaGen = 0;
static WORD g_gammaRamp[3][256];
static volatile SilGammaShm *g_gammaShm = NULL;

static void sil_copy_words(volatile WORD *dst, const WORD *src, unsigned int count) {
    unsigned int i;
    for (i = 0; i < count; ++i) dst[i] = src[i];
}

static BOOL WINAPI sil_hook_SetDeviceGammaRamp(HDC hdc, LPVOID lpRamp) {
    const WORD *src = (const WORD *)lpRamp;
    uint32_t nonId = 0;
    unsigned int c, i;
    (void)hdc;
    if (!src) return FALSE;
    for (c = 0; c < 3 && !nonId; ++c) {
        for (i = 0; i < 256; ++i) {
            int diff = (int)src[c * 256 + i] - (int)(i * 257);
            if (diff > 512 || diff < -512) {
                nonId = 1;
                break;
            }
        }
    }
    EnterCriticalSection(&g_gammaCS);
    sil_copy_words(&g_gammaRamp[0][0], src, 3 * 256);
    g_gammaSet = TRUE;
    if (g_gammaShm) {
        sil_copy_words(&g_gammaShm->ramp[0][0], src, 3 * 256);
        g_gammaShm->magic = SIL_GAMMA_MAGIC;
        g_gammaShm->nonIdentity = nonId;
        __sync_synchronize();
        ++g_gammaGen;
        __atomic_store_n(&g_gammaShm->gen, g_gammaGen, __ATOMIC_RELEASE);
    }
    LeaveCriticalSection(&g_gammaCS);
    return TRUE;
}

static BOOL WINAPI sil_hook_GetDeviceGammaRamp(HDC hdc, LPVOID lpRamp) {
    WORD *dst = (WORD *)lpRamp;
    unsigned int c, i;
    (void)hdc;
    if (!dst) return FALSE;
    EnterCriticalSection(&g_gammaCS);
    if (g_gammaSet) {
        sil_copy_words(dst, &g_gammaRamp[0][0], 3 * 256);
    } else {
        for (c = 0; c < 3; ++c)
            for (i = 0; i < 256; ++i)
                dst[c * 256 + i] = (WORD)(i * 257);
    }
    LeaveCriticalSection(&g_gammaCS);
    return TRUE;
}

static BOOL sil_patch_jmp5(void *target, void *dest) {
    BYTE *p = (BYTE *)target;
    DWORD oldProt = 0;
    INT_PTR rel;
    if (!p || !dest) return FALSE;
    if (!VirtualProtect(p, 5, PAGE_EXECUTE_READWRITE, &oldProt)) return FALSE;
    rel = (BYTE *)dest - (p + 5);
    p[0] = 0xE9;
    *(DWORD *)(p + 1) = (DWORD)rel;
    VirtualProtect(p, 5, oldProt, &oldProt);
    FlushInstructionCache(GetCurrentProcess(), p, 5);
    return TRUE;
}

static void sil_install_gamma_hook(void) {
    char rawPath[1024];
    char winPath[1040];
    DWORD len, out = 0, i;
    HANDLE hFile, hMap;
    void *view;
    HMODULE hGdi;
    void *pSet, *pGet;
    unsigned int c, idx;

    if (g_gammaHooked) return;
    len = GetEnvironmentVariableA("SIL_WMGL_GAMMA_FILE", rawPath, sizeof(rawPath));
    if (len == 0 || len >= sizeof(rawPath) - 4) return;

    if (rawPath[0] == '/') {
        winPath[out++] = 'Z';
        winPath[out++] = ':';
    }
    for (i = 0; i < len && out < sizeof(winPath) - 1; ++i) {
        char ch = rawPath[i];
        winPath[out++] = (ch == '/') ? '\\' : ch;
    }
    winPath[out] = '\0';

    hFile = CreateFileA(winPath, GENERIC_READ | GENERIC_WRITE,
                        FILE_SHARE_READ | FILE_SHARE_WRITE,
                        NULL, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (hFile == INVALID_HANDLE_VALUE) return;

    if (GetFileSize(hFile, NULL) < 4096) {
        SetFilePointer(hFile, 4096, NULL, FILE_BEGIN);
        SetEndOfFile(hFile);
    }
    hMap = CreateFileMappingA(hFile, NULL, PAGE_READWRITE, 0, 4096, NULL);
    CloseHandle(hFile);
    if (!hMap) return;

    view = MapViewOfFile(hMap, FILE_MAP_ALL_ACCESS, 0, 0, 4096);
    CloseHandle(hMap);
    if (!view) return;

    hGdi = GetModuleHandleA("gdi32.dll");
    if (!hGdi) return;
    pSet = (void *)GetProcAddress(hGdi, "SetDeviceGammaRamp");
    pGet = (void *)GetProcAddress(hGdi, "GetDeviceGammaRamp");
    if (!pSet || !pGet) return;

    InitializeCriticalSection(&g_gammaCS);
    for (c = 0; c < 3; ++c)
        for (idx = 0; idx < 256; ++idx)
            g_gammaRamp[c][idx] = (WORD)(idx * 257);

    g_gammaShm = (volatile SilGammaShm *)view;
    sil_copy_words(&g_gammaShm->ramp[0][0], &g_gammaRamp[0][0], 3 * 256);
    g_gammaShm->magic = SIL_GAMMA_MAGIC;
    g_gammaShm->nonIdentity = 0;
    __sync_synchronize();
    g_gammaGen = 1;
    __atomic_store_n(&g_gammaShm->gen, g_gammaGen, __ATOMIC_RELEASE);

    if (sil_patch_jmp5(pSet, (void *)sil_hook_SetDeviceGammaRamp) &&
        sil_patch_jmp5(pGet, (void *)sil_hook_GetDeviceGammaRamp)) {
        g_gammaHooked = TRUE;
    }
}

BOOL WINAPI DllMain(HINSTANCE hinst, DWORD reason, LPVOID reserved) {
    (void)reserved;
    if (reason == DLL_PROCESS_ATTACH) {
        DisableThreadLibraryCalls(hinst);
        sil_install_gamma_hook();
    }
    return TRUE;
}
