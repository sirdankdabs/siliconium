/*
 * Siliconium opengl32.dll forwarder & PE-side optimizer for WineMetalGL (i386).
 *
 * All OpenGL / WGL exports forward directly to winemetalgl.dll via wmgl-opengl32.def,
 * except for:
 * 1. Gamma hook (SIL_WMGL_GAMMA_FILE): DllMain installs a 5-byte JMP hook on
 *    gdi32.dll!SetDeviceGammaRamp and GetDeviceGammaRamp so Call of Duty (1 / UO)
 *    keeps full in-game overbright lighting and live r_gamma adjustment through
 *    WineMetalGL's GPU present LUT shader without ever modifying macOS display gamma.
 * 2. PE-side lazy VBO binding (SIL_WMGL_LAZY_BIND, enabled by default):
 *    Tracks GL_ARRAY_BUFFER and GL_ELEMENT_ARRAY_BUFFER bindings per thread on the
 *    PE side and only flushes changes to winemetalgl.dll right before GL calls that
 *    actually read them (pointer setup, draws, buffer data/map/query, client attrib
 *    stack). Eliminates redundant glBindBufferARB(GL_ARRAY_BUFFER, 0) -> bind(next)
 *    PE->Unix transitions in CoD 1 / UO without changing OpenGL semantics.
 */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdint.h>
#include <stddef.h>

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

/* -------------------------------------------------------------------------- */
/* PE-side lazy VBO binding (GL_ARRAY_BUFFER / GL_ELEMENT_ARRAY_BUFFER)       */
/* -------------------------------------------------------------------------- */

typedef unsigned int GLenum;
typedef unsigned int GLuint;
typedef int GLint;
typedef int GLsizei;
typedef unsigned int GLbitfield;
typedef unsigned char GLboolean;
typedef ptrdiff_t GLsizeiptr;
typedef ptrdiff_t GLintptr;

#define GL_ARRAY_BUFFER                  0x8892u
#define GL_ELEMENT_ARRAY_BUFFER          0x8893u
#define GL_ARRAY_BUFFER_BINDING          0x8894u
#define GL_ELEMENT_ARRAY_BUFFER_BINDING  0x8895u
#define GL_WEIGHT_ARRAY_BUFFER_BINDING   0x889Fu

typedef struct {
    GLuint desired_array;
    GLuint active_array;
    BOOL known_array;
    BOOL dirty_array;
    GLuint desired_elem;
    GLuint active_elem;
    BOOL known_elem;
    BOOL dirty_elem;
} SilLazyBufState;

static BOOL g_lazyEnabled = TRUE;
static DWORD g_lazyTls = TLS_OUT_OF_INDEXES;
static HMODULE g_wmgl = NULL;

static HMODULE sil_get_wmgl(void) {
    HMODULE h = __atomic_load_n(&g_wmgl, __ATOMIC_ACQUIRE);
    if (!h) {
        h = GetModuleHandleA("winemetalgl.dll");
        if (!h) h = LoadLibraryA("winemetalgl.dll");
        if (h) __atomic_store_n(&g_wmgl, h, __ATOMIC_RELEASE);
    }
    return h;
}

static void *sil_wmgl_sym(const char *name) {
    HMODULE h = sil_get_wmgl();
    return h ? (void *)GetProcAddress(h, name) : NULL;
}

static SilLazyBufState *sil_lazy_state(void) {
    SilLazyBufState *st;
    if (!g_lazyEnabled || g_lazyTls == TLS_OUT_OF_INDEXES) return NULL;
    st = (SilLazyBufState *)TlsGetValue(g_lazyTls);
    if (!st) {
        st = (SilLazyBufState *)HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, sizeof(*st));
        if (st) TlsSetValue(g_lazyTls, st);
    }
    return st;
}

static void sil_lazy_reset(void) {
    SilLazyBufState *st;
    if (g_lazyTls == TLS_OUT_OF_INDEXES) return;
    st = (SilLazyBufState *)TlsGetValue(g_lazyTls);
    if (st) {
        st->desired_array = 0;
        st->active_array = 0;
        st->known_array = FALSE;
        st->dirty_array = FALSE;
        st->desired_elem = 0;
        st->active_elem = 0;
        st->known_elem = FALSE;
        st->dirty_elem = FALSE;
    }
}

typedef void (WINAPI *PFN_glBindBuffer)(GLenum, GLuint);
static PFN_glBindBuffer g_real_glBindBuffer = NULL;
static PFN_glBindBuffer g_real_glBindBufferARB = NULL;

static PFN_glBindBuffer sil_bind_fn(void) {
    PFN_glBindBuffer fn = __atomic_load_n(&g_real_glBindBufferARB, __ATOMIC_ACQUIRE);
    if (!fn) fn = __atomic_load_n(&g_real_glBindBuffer, __ATOMIC_ACQUIRE);
    return fn;
}

static void sil_flush_array(SilLazyBufState *st) {
    if (st && st->dirty_array) {
        PFN_glBindBuffer fn = sil_bind_fn();
        if (fn) fn(GL_ARRAY_BUFFER, st->desired_array);
        st->active_array = st->desired_array;
        st->known_array = TRUE;
        st->dirty_array = FALSE;
    }
}

static void sil_flush_elem(SilLazyBufState *st) {
    if (st && st->dirty_elem) {
        PFN_glBindBuffer fn = sil_bind_fn();
        if (fn) fn(GL_ELEMENT_ARRAY_BUFFER, st->desired_elem);
        st->active_elem = st->desired_elem;
        st->known_elem = TRUE;
        st->dirty_elem = FALSE;
    }
}

static void sil_flush_both(void) {
    SilLazyBufState *st = sil_lazy_state();
    if (st) {
        sil_flush_array(st);
        sil_flush_elem(st);
    }
}

static void sil_flush_array_only(void) {
    SilLazyBufState *st = sil_lazy_state();
    if (st) sil_flush_array(st);
}

static void sil_flush_target(GLenum target) {
    if (target == GL_ARRAY_BUFFER) {
        sil_flush_array_only();
    } else if (target == GL_ELEMENT_ARRAY_BUFFER) {
        SilLazyBufState *st = sil_lazy_state();
        if (st) sil_flush_elem(st);
    }
}

static BOOL sil_handle_bind(GLenum target, GLuint buffer) {
    SilLazyBufState *st;
    if (!g_lazyEnabled) return FALSE;
    if (target == GL_ARRAY_BUFFER) {
        st = sil_lazy_state();
        if (!st) return FALSE;
        if (st->known_array) {
            if (st->desired_array == buffer) return TRUE;
            st->desired_array = buffer;
            st->dirty_array = (buffer != st->active_array);
            return TRUE;
        }
        if (st->dirty_array && st->desired_array == buffer) return TRUE;
        st->desired_array = buffer;
        st->dirty_array = TRUE;
        return TRUE;
    }
    if (target == GL_ELEMENT_ARRAY_BUFFER) {
        st = sil_lazy_state();
        if (!st) return FALSE;
        if (st->known_elem) {
            if (st->desired_elem == buffer) return TRUE;
            st->desired_elem = buffer;
            st->dirty_elem = (buffer != st->active_elem);
            return TRUE;
        }
        if (st->dirty_elem && st->desired_elem == buffer) return TRUE;
        st->desired_elem = buffer;
        st->dirty_elem = TRUE;
        return TRUE;
    }
    return FALSE;
}

static void WINAPI sil_hk_glBindBuffer(GLenum target, GLuint buffer) {
    if (sil_handle_bind(target, buffer)) return;
    {
        PFN_glBindBuffer fn = __atomic_load_n(&g_real_glBindBuffer, __ATOMIC_ACQUIRE);
        if (fn) fn(target, buffer);
    }
}

static void WINAPI sil_hk_glBindBufferARB(GLenum target, GLuint buffer) {
    if (sil_handle_bind(target, buffer)) return;
    {
        PFN_glBindBuffer fn = __atomic_load_n(&g_real_glBindBufferARB, __ATOMIC_ACQUIRE);
        if (fn) fn(target, buffer);
    }
}

/* --- Static opengl32.dll exports wrapped for lazy flush --- */

typedef void (WINAPI *PFN_glArrayElement)(GLint);
typedef void (WINAPI *PFN_glColorPointer)(GLint, GLenum, GLsizei, const void *);
typedef void (WINAPI *PFN_glDrawArrays)(GLenum, GLint, GLsizei);
typedef void (WINAPI *PFN_glDrawElements)(GLenum, GLsizei, GLenum, const void *);
typedef void (WINAPI *PFN_glEdgeFlagPointer)(GLsizei, const void *);
typedef void (WINAPI *PFN_glGetIntegerv)(GLenum, GLint *);
typedef void (WINAPI *PFN_glGetPointerv)(GLenum, void **);
typedef void (WINAPI *PFN_glIndexPointer)(GLenum, GLsizei, const void *);
typedef void (WINAPI *PFN_glInterleavedArrays)(GLenum, GLsizei, const void *);
typedef void (WINAPI *PFN_glNormalPointer)(GLenum, GLsizei, const void *);
typedef void (WINAPI *PFN_glPopClientAttrib)(void);
typedef void (WINAPI *PFN_glPushClientAttrib)(GLbitfield);
typedef void (WINAPI *PFN_glTexCoordPointer)(GLint, GLenum, GLsizei, const void *);
typedef void (WINAPI *PFN_glVertexPointer)(GLint, GLenum, GLsizei, const void *);
typedef BOOL (WINAPI *PFN_wglDeleteContext)(HGLRC);
typedef PROC (WINAPI *PFN_wglGetProcAddress)(LPCSTR);
typedef BOOL (WINAPI *PFN_wglMakeCurrent)(HDC, HGLRC);

#define RESOLVE_STATIC(var, type, name) \
    static type var = NULL; \
    do { \
        if (!var) { \
            type tmp = (type)sil_wmgl_sym(name); \
            if (tmp) __atomic_store_n(&var, tmp, __ATOMIC_RELEASE); \
        } \
    } while (0)

void WINAPI sil_glArrayElement(GLint i) {
    RESOLVE_STATIC(real_fn, PFN_glArrayElement, "glArrayElement");
    sil_flush_array_only();
    if (real_fn) real_fn(i);
}

void WINAPI sil_glColorPointer(GLint size, GLenum type, GLsizei stride, const void *pointer) {
    RESOLVE_STATIC(real_fn, PFN_glColorPointer, "glColorPointer");
    sil_flush_array_only();
    if (real_fn) real_fn(size, type, stride, pointer);
}

void WINAPI sil_glDrawArrays(GLenum mode, GLint first, GLsizei count) {
    RESOLVE_STATIC(real_fn, PFN_glDrawArrays, "glDrawArrays");
    sil_flush_array_only();
    if (real_fn) real_fn(mode, first, count);
}

void WINAPI sil_glDrawElements(GLenum mode, GLsizei count, GLenum type, const void *indices) {
    RESOLVE_STATIC(real_fn, PFN_glDrawElements, "glDrawElements");
    sil_flush_both();
    if (real_fn) real_fn(mode, count, type, indices);
}

void WINAPI sil_glEdgeFlagPointer(GLsizei stride, const void *pointer) {
    RESOLVE_STATIC(real_fn, PFN_glEdgeFlagPointer, "glEdgeFlagPointer");
    sil_flush_array_only();
    if (real_fn) real_fn(stride, pointer);
}

void WINAPI sil_glGetIntegerv(GLenum pname, GLint *data) {
    RESOLVE_STATIC(real_fn, PFN_glGetIntegerv, "glGetIntegerv");
    if (pname >= GL_ARRAY_BUFFER_BINDING && pname <= GL_WEIGHT_ARRAY_BUFFER_BINDING) {
        sil_flush_both();
    }
    if (real_fn) real_fn(pname, data);
}

void WINAPI sil_glGetPointerv(GLenum pname, void **params) {
    RESOLVE_STATIC(real_fn, PFN_glGetPointerv, "glGetPointerv");
    sil_flush_array_only();
    if (real_fn) real_fn(pname, params);
}

void WINAPI sil_glIndexPointer(GLenum type, GLsizei stride, const void *pointer) {
    RESOLVE_STATIC(real_fn, PFN_glIndexPointer, "glIndexPointer");
    sil_flush_array_only();
    if (real_fn) real_fn(type, stride, pointer);
}

void WINAPI sil_glInterleavedArrays(GLenum format, GLsizei stride, const void *pointer) {
    RESOLVE_STATIC(real_fn, PFN_glInterleavedArrays, "glInterleavedArrays");
    sil_flush_array_only();
    if (real_fn) real_fn(format, stride, pointer);
}

void WINAPI sil_glNormalPointer(GLenum type, GLsizei stride, const void *pointer) {
    RESOLVE_STATIC(real_fn, PFN_glNormalPointer, "glNormalPointer");
    sil_flush_array_only();
    if (real_fn) real_fn(type, stride, pointer);
}

void WINAPI sil_glPopClientAttrib(void) {
    RESOLVE_STATIC(real_fn, PFN_glPopClientAttrib, "glPopClientAttrib");
    sil_flush_both();
    if (real_fn) real_fn();
    sil_lazy_reset();
}

void WINAPI sil_glPushClientAttrib(GLbitfield mask) {
    RESOLVE_STATIC(real_fn, PFN_glPushClientAttrib, "glPushClientAttrib");
    sil_flush_both();
    if (real_fn) real_fn(mask);
}

void WINAPI sil_glTexCoordPointer(GLint size, GLenum type, GLsizei stride, const void *pointer) {
    RESOLVE_STATIC(real_fn, PFN_glTexCoordPointer, "glTexCoordPointer");
    sil_flush_array_only();
    if (real_fn) real_fn(size, type, stride, pointer);
}

void WINAPI sil_glVertexPointer(GLint size, GLenum type, GLsizei stride, const void *pointer) {
    RESOLVE_STATIC(real_fn, PFN_glVertexPointer, "glVertexPointer");
    sil_flush_array_only();
    if (real_fn) real_fn(size, type, stride, pointer);
}

BOOL WINAPI sil_wglDeleteContext(HGLRC hglrc) {
    RESOLVE_STATIC(real_fn, PFN_wglDeleteContext, "wglDeleteContext");
    sil_lazy_reset();
    return real_fn ? real_fn(hglrc) : FALSE;
}

BOOL WINAPI sil_wglMakeCurrent(HDC hdc, HGLRC hglrc) {
    RESOLVE_STATIC(real_fn, PFN_wglMakeCurrent, "wglMakeCurrent");
    sil_lazy_reset();
    return real_fn ? real_fn(hdc, hglrc) : FALSE;
}

/* --- Extension functions resolved via wglGetProcAddress --- */

typedef void (WINAPI *PFN_glBufferData)(GLenum, GLsizeiptr, const void *, GLenum);
typedef void (WINAPI *PFN_glBufferSubData)(GLenum, GLintptr, GLsizeiptr, const void *);
typedef void (WINAPI *PFN_glGetBufferSubData)(GLenum, GLintptr, GLsizeiptr, void *);
typedef void *(WINAPI *PFN_glMapBuffer)(GLenum, GLenum);
typedef void *(WINAPI *PFN_glMapBufferRange)(GLenum, GLintptr, GLsizeiptr, GLbitfield);
typedef GLboolean (WINAPI *PFN_glUnmapBuffer)(GLenum);
typedef void (WINAPI *PFN_glFlushMappedBufferRange)(GLenum, GLintptr, GLsizeiptr);
typedef void (WINAPI *PFN_glGetBufferParameteriv)(GLenum, GLenum, GLint *);
typedef void (WINAPI *PFN_glGetBufferParameteri64v)(GLenum, GLenum, int64_t *);
typedef void (WINAPI *PFN_glGetBufferPointerv)(GLenum, GLenum, void **);
typedef void (WINAPI *PFN_glDeleteBuffers)(GLsizei, const GLuint *);
typedef void (WINAPI *PFN_glVertexAttribPointer)(GLuint, GLint, GLenum, GLboolean, GLsizei, const void *);
typedef void (WINAPI *PFN_glVertexAttribIPointer)(GLuint, GLint, GLenum, GLsizei, const void *);
typedef void (WINAPI *PFN_glSecondaryColorPointer)(GLint, GLenum, GLsizei, const void *);
typedef void (WINAPI *PFN_glFogCoordPointer)(GLenum, GLsizei, const void *);
typedef void (WINAPI *PFN_glDrawRangeElements)(GLenum, GLuint, GLuint, GLsizei, GLenum, const void *);
typedef void (WINAPI *PFN_glDrawElementsBaseVertex)(GLenum, GLsizei, GLenum, const void *, GLint);
typedef void (WINAPI *PFN_glDrawRangeElementsBaseVertex)(GLenum, GLuint, GLuint, GLsizei, GLenum, const void *, GLint);
typedef void (WINAPI *PFN_glDrawArraysInstanced)(GLenum, GLint, GLsizei, GLsizei);
typedef void (WINAPI *PFN_glDrawElementsInstanced)(GLenum, GLsizei, GLenum, const void *, GLsizei);
typedef void (WINAPI *PFN_glDrawElementsInstancedBaseVertex)(GLenum, GLsizei, GLenum, const void *, GLsizei, GLint);
typedef void (WINAPI *PFN_glMultiDrawArrays)(GLenum, const GLint *, const GLsizei *, GLsizei);
typedef void (WINAPI *PFN_glMultiDrawElements)(GLenum, const GLsizei *, GLenum, const void *const *, GLsizei);
typedef void (WINAPI *PFN_glMultiDrawElementsBaseVertex)(GLenum, const GLsizei *, GLenum, const void *const *, GLsizei, const GLint *);
typedef void (WINAPI *PFN_glLockArraysEXT)(GLint, GLsizei);

static PFN_glBufferData g_real_glBufferData = NULL, g_real_glBufferDataARB = NULL;
static PFN_glBufferSubData g_real_glBufferSubData = NULL, g_real_glBufferSubDataARB = NULL;
static PFN_glGetBufferSubData g_real_glGetBufferSubData = NULL, g_real_glGetBufferSubDataARB = NULL;
static PFN_glMapBuffer g_real_glMapBuffer = NULL, g_real_glMapBufferARB = NULL;
static PFN_glMapBufferRange g_real_glMapBufferRange = NULL;
static PFN_glUnmapBuffer g_real_glUnmapBuffer = NULL, g_real_glUnmapBufferARB = NULL;
static PFN_glFlushMappedBufferRange g_real_glFlushMappedBufferRange = NULL;
static PFN_glGetBufferParameteriv g_real_glGetBufferParameteriv = NULL, g_real_glGetBufferParameterivARB = NULL;
static PFN_glGetBufferParameteri64v g_real_glGetBufferParameteri64v = NULL;
static PFN_glGetBufferPointerv g_real_glGetBufferPointerv = NULL, g_real_glGetBufferPointervARB = NULL;
static PFN_glDeleteBuffers g_real_glDeleteBuffers = NULL, g_real_glDeleteBuffersARB = NULL;
static PFN_glVertexAttribPointer g_real_glVertexAttribPointer = NULL, g_real_glVertexAttribPointerARB = NULL;
static PFN_glVertexAttribIPointer g_real_glVertexAttribIPointer = NULL;
static PFN_glSecondaryColorPointer g_real_glSecondaryColorPointer = NULL, g_real_glSecondaryColorPointerEXT = NULL;
static PFN_glFogCoordPointer g_real_glFogCoordPointer = NULL, g_real_glFogCoordPointerEXT = NULL;
static PFN_glDrawRangeElements g_real_glDrawRangeElements = NULL, g_real_glDrawRangeElementsEXT = NULL;
static PFN_glDrawElementsBaseVertex g_real_glDrawElementsBaseVertex = NULL;
static PFN_glDrawRangeElementsBaseVertex g_real_glDrawRangeElementsBaseVertex = NULL;
static PFN_glDrawArraysInstanced g_real_glDrawArraysInstanced = NULL, g_real_glDrawArraysInstancedARB = NULL, g_real_glDrawArraysInstancedEXT = NULL;
static PFN_glDrawElementsInstanced g_real_glDrawElementsInstanced = NULL, g_real_glDrawElementsInstancedARB = NULL, g_real_glDrawElementsInstancedEXT = NULL;
static PFN_glDrawElementsInstancedBaseVertex g_real_glDrawElementsInstancedBaseVertex = NULL;
static PFN_glMultiDrawArrays g_real_glMultiDrawArrays = NULL, g_real_glMultiDrawArraysEXT = NULL;
static PFN_glMultiDrawElements g_real_glMultiDrawElements = NULL, g_real_glMultiDrawElementsEXT = NULL;
static PFN_glMultiDrawElementsBaseVertex g_real_glMultiDrawElementsBaseVertex = NULL;
static PFN_glLockArraysEXT g_real_glLockArraysEXT = NULL;

#define DEF_BUF_DATA(hk, real_var) \
    static void WINAPI hk(GLenum target, GLsizeiptr size, const void *data, GLenum usage) { \
        sil_flush_target(target); \
        if (real_var) real_var(target, size, data, usage); \
    }
DEF_BUF_DATA(sil_hk_glBufferData, g_real_glBufferData)
DEF_BUF_DATA(sil_hk_glBufferDataARB, g_real_glBufferDataARB)

#define DEF_BUF_SUBDATA(hk, real_var) \
    static void WINAPI hk(GLenum target, GLintptr offset, GLsizeiptr size, const void *data) { \
        sil_flush_target(target); \
        if (real_var) real_var(target, offset, size, data); \
    }
DEF_BUF_SUBDATA(sil_hk_glBufferSubData, g_real_glBufferSubData)
DEF_BUF_SUBDATA(sil_hk_glBufferSubDataARB, g_real_glBufferSubDataARB)

#define DEF_GET_BUF_SUBDATA(hk, real_var) \
    static void WINAPI hk(GLenum target, GLintptr offset, GLsizeiptr size, void *data) { \
        sil_flush_target(target); \
        if (real_var) real_var(target, offset, size, data); \
    }
DEF_GET_BUF_SUBDATA(sil_hk_glGetBufferSubData, g_real_glGetBufferSubData)
DEF_GET_BUF_SUBDATA(sil_hk_glGetBufferSubDataARB, g_real_glGetBufferSubDataARB)

#define DEF_MAP_BUF(hk, real_var) \
    static void *WINAPI hk(GLenum target, GLenum access) { \
        sil_flush_target(target); \
        return real_var ? real_var(target, access) : NULL; \
    }
DEF_MAP_BUF(sil_hk_glMapBuffer, g_real_glMapBuffer)
DEF_MAP_BUF(sil_hk_glMapBufferARB, g_real_glMapBufferARB)

static void *WINAPI sil_hk_glMapBufferRange(GLenum target, GLintptr offset, GLsizeiptr length, GLbitfield access) {
    sil_flush_target(target);
    return g_real_glMapBufferRange ? g_real_glMapBufferRange(target, offset, length, access) : NULL;
}

#define DEF_UNMAP_BUF(hk, real_var) \
    static GLboolean WINAPI hk(GLenum target) { \
        sil_flush_target(target); \
        return real_var ? real_var(target) : 0; \
    }
DEF_UNMAP_BUF(sil_hk_glUnmapBuffer, g_real_glUnmapBuffer)
DEF_UNMAP_BUF(sil_hk_glUnmapBufferARB, g_real_glUnmapBufferARB)

static void WINAPI sil_hk_glFlushMappedBufferRange(GLenum target, GLintptr offset, GLsizeiptr length) {
    sil_flush_target(target);
    if (g_real_glFlushMappedBufferRange) g_real_glFlushMappedBufferRange(target, offset, length);
}

#define DEF_GET_BUF_PARAM_IV(hk, real_var) \
    static void WINAPI hk(GLenum target, GLenum pname, GLint *params) { \
        sil_flush_target(target); \
        if (real_var) real_var(target, pname, params); \
    }
DEF_GET_BUF_PARAM_IV(sil_hk_glGetBufferParameteriv, g_real_glGetBufferParameteriv)
DEF_GET_BUF_PARAM_IV(sil_hk_glGetBufferParameterivARB, g_real_glGetBufferParameterivARB)

static void WINAPI sil_hk_glGetBufferParameteri64v(GLenum target, GLenum pname, int64_t *params) {
    sil_flush_target(target);
    if (g_real_glGetBufferParameteri64v) g_real_glGetBufferParameteri64v(target, pname, params);
}

#define DEF_GET_BUF_PTR(hk, real_var) \
    static void WINAPI hk(GLenum target, GLenum pname, void **params) { \
        sil_flush_target(target); \
        if (real_var) real_var(target, pname, params); \
    }
DEF_GET_BUF_PTR(sil_hk_glGetBufferPointerv, g_real_glGetBufferPointerv)
DEF_GET_BUF_PTR(sil_hk_glGetBufferPointervARB, g_real_glGetBufferPointervARB)

static void sil_delete_buffers_common(PFN_glDeleteBuffers fn, GLsizei n, const GLuint *buffers) {
    SilLazyBufState *st = sil_lazy_state();
    if (st) {
        sil_flush_array(st);
        sil_flush_elem(st);
        if (buffers && n > 0) {
            GLsizei i;
            for (i = 0; i < n; ++i) {
                if (buffers[i] != 0) {
                    if (st->active_array == buffers[i]) {
                        st->active_array = 0;
                        st->desired_array = 0;
                    }
                    if (st->active_elem == buffers[i]) {
                        st->active_elem = 0;
                        st->desired_elem = 0;
                    }
                }
            }
        }
    }
    if (fn) fn(n, buffers);
}

static void WINAPI sil_hk_glDeleteBuffers(GLsizei n, const GLuint *buffers) {
    sil_delete_buffers_common(g_real_glDeleteBuffers, n, buffers);
}

static void WINAPI sil_hk_glDeleteBuffersARB(GLsizei n, const GLuint *buffers) {
    sil_delete_buffers_common(g_real_glDeleteBuffersARB, n, buffers);
}

#define DEF_VAP(hk, real_var) \
    static void WINAPI hk(GLuint index, GLint size, GLenum type, GLboolean normalized, GLsizei stride, const void *pointer) { \
        sil_flush_array_only(); \
        if (real_var) real_var(index, size, type, normalized, stride, pointer); \
    }
DEF_VAP(sil_hk_glVertexAttribPointer, g_real_glVertexAttribPointer)
DEF_VAP(sil_hk_glVertexAttribPointerARB, g_real_glVertexAttribPointerARB)

static void WINAPI sil_hk_glVertexAttribIPointer(GLuint index, GLint size, GLenum type, GLsizei stride, const void *pointer) {
    sil_flush_array_only();
    if (g_real_glVertexAttribIPointer) g_real_glVertexAttribIPointer(index, size, type, stride, pointer);
}

#define DEF_SECCOLOR(hk, real_var) \
    static void WINAPI hk(GLint size, GLenum type, GLsizei stride, const void *pointer) { \
        sil_flush_array_only(); \
        if (real_var) real_var(size, type, stride, pointer); \
    }
DEF_SECCOLOR(sil_hk_glSecondaryColorPointer, g_real_glSecondaryColorPointer)
DEF_SECCOLOR(sil_hk_glSecondaryColorPointerEXT, g_real_glSecondaryColorPointerEXT)

#define DEF_FOGCOORD(hk, real_var) \
    static void WINAPI hk(GLenum type, GLsizei stride, const void *pointer) { \
        sil_flush_array_only(); \
        if (real_var) real_var(type, stride, pointer); \
    }
DEF_FOGCOORD(sil_hk_glFogCoordPointer, g_real_glFogCoordPointer)
DEF_FOGCOORD(sil_hk_glFogCoordPointerEXT, g_real_glFogCoordPointerEXT)

#define DEF_DRAW_RANGE(hk, real_var) \
    static void WINAPI hk(GLenum mode, GLuint start, GLuint end, GLsizei count, GLenum type, const void *indices) { \
        sil_flush_both(); \
        if (real_var) real_var(mode, start, end, count, type, indices); \
    }
DEF_DRAW_RANGE(sil_hk_glDrawRangeElements, g_real_glDrawRangeElements)
DEF_DRAW_RANGE(sil_hk_glDrawRangeElementsEXT, g_real_glDrawRangeElementsEXT)

static void WINAPI sil_hk_glDrawElementsBaseVertex(GLenum mode, GLsizei count, GLenum type, const void *indices, GLint basevertex) {
    sil_flush_both();
    if (g_real_glDrawElementsBaseVertex) g_real_glDrawElementsBaseVertex(mode, count, type, indices, basevertex);
}

static void WINAPI sil_hk_glDrawRangeElementsBaseVertex(GLenum mode, GLuint start, GLuint end, GLsizei count, GLenum type, const void *indices, GLint basevertex) {
    sil_flush_both();
    if (g_real_glDrawRangeElementsBaseVertex) g_real_glDrawRangeElementsBaseVertex(mode, start, end, count, type, indices, basevertex);
}

#define DEF_DRAW_ARRAYS_INST(hk, real_var) \
    static void WINAPI hk(GLenum mode, GLint first, GLsizei count, GLsizei instancecount) { \
        sil_flush_array_only(); \
        if (real_var) real_var(mode, first, count, instancecount); \
    }
DEF_DRAW_ARRAYS_INST(sil_hk_glDrawArraysInstanced, g_real_glDrawArraysInstanced)
DEF_DRAW_ARRAYS_INST(sil_hk_glDrawArraysInstancedARB, g_real_glDrawArraysInstancedARB)
DEF_DRAW_ARRAYS_INST(sil_hk_glDrawArraysInstancedEXT, g_real_glDrawArraysInstancedEXT)

#define DEF_DRAW_ELEM_INST(hk, real_var) \
    static void WINAPI hk(GLenum mode, GLsizei count, GLenum type, const void *indices, GLsizei instancecount) { \
        sil_flush_both(); \
        if (real_var) real_var(mode, count, type, indices, instancecount); \
    }
DEF_DRAW_ELEM_INST(sil_hk_glDrawElementsInstanced, g_real_glDrawElementsInstanced)
DEF_DRAW_ELEM_INST(sil_hk_glDrawElementsInstancedARB, g_real_glDrawElementsInstancedARB)
DEF_DRAW_ELEM_INST(sil_hk_glDrawElementsInstancedEXT, g_real_glDrawElementsInstancedEXT)

static void WINAPI sil_hk_glDrawElementsInstancedBaseVertex(GLenum mode, GLsizei count, GLenum type, const void *indices, GLsizei instancecount, GLint basevertex) {
    sil_flush_both();
    if (g_real_glDrawElementsInstancedBaseVertex) g_real_glDrawElementsInstancedBaseVertex(mode, count, type, indices, instancecount, basevertex);
}

#define DEF_MULTI_ARRAYS(hk, real_var) \
    static void WINAPI hk(GLenum mode, const GLint *first, const GLsizei *count, GLsizei drawcount) { \
        sil_flush_array_only(); \
        if (real_var) real_var(mode, first, count, drawcount); \
    }
DEF_MULTI_ARRAYS(sil_hk_glMultiDrawArrays, g_real_glMultiDrawArrays)
DEF_MULTI_ARRAYS(sil_hk_glMultiDrawArraysEXT, g_real_glMultiDrawArraysEXT)

#define DEF_MULTI_ELEM(hk, real_var) \
    static void WINAPI hk(GLenum mode, const GLsizei *count, GLenum type, const void *const *indices, GLsizei drawcount) { \
        sil_flush_both(); \
        if (real_var) real_var(mode, count, type, indices, drawcount); \
    }
DEF_MULTI_ELEM(sil_hk_glMultiDrawElements, g_real_glMultiDrawElements)
DEF_MULTI_ELEM(sil_hk_glMultiDrawElementsEXT, g_real_glMultiDrawElementsEXT)

static void WINAPI sil_hk_glMultiDrawElementsBaseVertex(GLenum mode, const GLsizei *count, GLenum type, const void *const *indices, GLsizei drawcount, const GLint *basevertex) {
    sil_flush_both();
    if (g_real_glMultiDrawElementsBaseVertex) g_real_glMultiDrawElementsBaseVertex(mode, count, type, indices, drawcount, basevertex);
}

static void WINAPI sil_hk_glLockArraysEXT(GLint first, GLsizei count) {
    sil_flush_array_only();
    if (g_real_glLockArraysEXT) g_real_glLockArraysEXT(first, count);
}

static BOOL sil_streq(const char *a, const char *b) {
    while (*a && *a == *b) { ++a; ++b; }
    return *a == *b;
}

PROC WINAPI sil_wglGetProcAddress(LPCSTR lpszProc) {
    RESOLVE_STATIC(real_fn, PFN_wglGetProcAddress, "wglGetProcAddress");
    PROC p;
    if (!real_fn) return NULL;
    p = real_fn(lpszProc);
    if (!p || !lpszProc || !g_lazyEnabled) return p;

#define HOOK_PROC(extName, realVar, fnType, hkFn) \
    if (sil_streq(lpszProc, extName)) { \
        __atomic_store_n(&realVar, (fnType)p, __ATOMIC_RELEASE); \
        return (PROC)hkFn; \
    }

    HOOK_PROC("glBindBuffer", g_real_glBindBuffer, PFN_glBindBuffer, sil_hk_glBindBuffer)
    HOOK_PROC("glBindBufferARB", g_real_glBindBufferARB, PFN_glBindBuffer, sil_hk_glBindBufferARB)
    HOOK_PROC("glBufferData", g_real_glBufferData, PFN_glBufferData, sil_hk_glBufferData)
    HOOK_PROC("glBufferDataARB", g_real_glBufferDataARB, PFN_glBufferData, sil_hk_glBufferDataARB)
    HOOK_PROC("glBufferSubData", g_real_glBufferSubData, PFN_glBufferSubData, sil_hk_glBufferSubData)
    HOOK_PROC("glBufferSubDataARB", g_real_glBufferSubDataARB, PFN_glBufferSubData, sil_hk_glBufferSubDataARB)
    HOOK_PROC("glGetBufferSubData", g_real_glGetBufferSubData, PFN_glGetBufferSubData, sil_hk_glGetBufferSubData)
    HOOK_PROC("glGetBufferSubDataARB", g_real_glGetBufferSubDataARB, PFN_glGetBufferSubData, sil_hk_glGetBufferSubDataARB)
    HOOK_PROC("glMapBuffer", g_real_glMapBuffer, PFN_glMapBuffer, sil_hk_glMapBuffer)
    HOOK_PROC("glMapBufferARB", g_real_glMapBufferARB, PFN_glMapBuffer, sil_hk_glMapBufferARB)
    HOOK_PROC("glMapBufferRange", g_real_glMapBufferRange, PFN_glMapBufferRange, sil_hk_glMapBufferRange)
    HOOK_PROC("glUnmapBuffer", g_real_glUnmapBuffer, PFN_glUnmapBuffer, sil_hk_glUnmapBuffer)
    HOOK_PROC("glUnmapBufferARB", g_real_glUnmapBufferARB, PFN_glUnmapBuffer, sil_hk_glUnmapBufferARB)
    HOOK_PROC("glFlushMappedBufferRange", g_real_glFlushMappedBufferRange, PFN_glFlushMappedBufferRange, sil_hk_glFlushMappedBufferRange)
    HOOK_PROC("glGetBufferParameteriv", g_real_glGetBufferParameteriv, PFN_glGetBufferParameteriv, sil_hk_glGetBufferParameteriv)
    HOOK_PROC("glGetBufferParameterivARB", g_real_glGetBufferParameterivARB, PFN_glGetBufferParameteriv, sil_hk_glGetBufferParameterivARB)
    HOOK_PROC("glGetBufferParameteri64v", g_real_glGetBufferParameteri64v, PFN_glGetBufferParameteri64v, sil_hk_glGetBufferParameteri64v)
    HOOK_PROC("glGetBufferPointerv", g_real_glGetBufferPointerv, PFN_glGetBufferPointerv, sil_hk_glGetBufferPointerv)
    HOOK_PROC("glGetBufferPointervARB", g_real_glGetBufferPointervARB, PFN_glGetBufferPointerv, sil_hk_glGetBufferPointervARB)
    HOOK_PROC("glDeleteBuffers", g_real_glDeleteBuffers, PFN_glDeleteBuffers, sil_hk_glDeleteBuffers)
    HOOK_PROC("glDeleteBuffersARB", g_real_glDeleteBuffersARB, PFN_glDeleteBuffers, sil_hk_glDeleteBuffersARB)
    HOOK_PROC("glVertexAttribPointer", g_real_glVertexAttribPointer, PFN_glVertexAttribPointer, sil_hk_glVertexAttribPointer)
    HOOK_PROC("glVertexAttribPointerARB", g_real_glVertexAttribPointerARB, PFN_glVertexAttribPointer, sil_hk_glVertexAttribPointerARB)
    HOOK_PROC("glVertexAttribIPointer", g_real_glVertexAttribIPointer, PFN_glVertexAttribIPointer, sil_hk_glVertexAttribIPointer)
    HOOK_PROC("glSecondaryColorPointer", g_real_glSecondaryColorPointer, PFN_glSecondaryColorPointer, sil_hk_glSecondaryColorPointer)
    HOOK_PROC("glSecondaryColorPointerEXT", g_real_glSecondaryColorPointerEXT, PFN_glSecondaryColorPointer, sil_hk_glSecondaryColorPointerEXT)
    HOOK_PROC("glFogCoordPointer", g_real_glFogCoordPointer, PFN_glFogCoordPointer, sil_hk_glFogCoordPointer)
    HOOK_PROC("glFogCoordPointerEXT", g_real_glFogCoordPointerEXT, PFN_glFogCoordPointer, sil_hk_glFogCoordPointerEXT)
    HOOK_PROC("glDrawRangeElements", g_real_glDrawRangeElements, PFN_glDrawRangeElements, sil_hk_glDrawRangeElements)
    HOOK_PROC("glDrawRangeElementsEXT", g_real_glDrawRangeElementsEXT, PFN_glDrawRangeElements, sil_hk_glDrawRangeElementsEXT)
    HOOK_PROC("glDrawElementsBaseVertex", g_real_glDrawElementsBaseVertex, PFN_glDrawElementsBaseVertex, sil_hk_glDrawElementsBaseVertex)
    HOOK_PROC("glDrawRangeElementsBaseVertex", g_real_glDrawRangeElementsBaseVertex, PFN_glDrawRangeElementsBaseVertex, sil_hk_glDrawRangeElementsBaseVertex)
    HOOK_PROC("glDrawArraysInstanced", g_real_glDrawArraysInstanced, PFN_glDrawArraysInstanced, sil_hk_glDrawArraysInstanced)
    HOOK_PROC("glDrawArraysInstancedARB", g_real_glDrawArraysInstancedARB, PFN_glDrawArraysInstanced, sil_hk_glDrawArraysInstancedARB)
    HOOK_PROC("glDrawArraysInstancedEXT", g_real_glDrawArraysInstancedEXT, PFN_glDrawArraysInstanced, sil_hk_glDrawArraysInstancedEXT)
    HOOK_PROC("glDrawElementsInstanced", g_real_glDrawElementsInstanced, PFN_glDrawElementsInstanced, sil_hk_glDrawElementsInstanced)
    HOOK_PROC("glDrawElementsInstancedARB", g_real_glDrawElementsInstancedARB, PFN_glDrawElementsInstanced, sil_hk_glDrawElementsInstancedARB)
    HOOK_PROC("glDrawElementsInstancedEXT", g_real_glDrawElementsInstancedEXT, PFN_glDrawElementsInstanced, sil_hk_glDrawElementsInstancedEXT)
    HOOK_PROC("glDrawElementsInstancedBaseVertex", g_real_glDrawElementsInstancedBaseVertex, PFN_glDrawElementsInstancedBaseVertex, sil_hk_glDrawElementsInstancedBaseVertex)
    HOOK_PROC("glMultiDrawArrays", g_real_glMultiDrawArrays, PFN_glMultiDrawArrays, sil_hk_glMultiDrawArrays)
    HOOK_PROC("glMultiDrawArraysEXT", g_real_glMultiDrawArraysEXT, PFN_glMultiDrawArrays, sil_hk_glMultiDrawArraysEXT)
    HOOK_PROC("glMultiDrawElements", g_real_glMultiDrawElements, PFN_glMultiDrawElements, sil_hk_glMultiDrawElements)
    HOOK_PROC("glMultiDrawElementsEXT", g_real_glMultiDrawElementsEXT, PFN_glMultiDrawElements, sil_hk_glMultiDrawElementsEXT)
    HOOK_PROC("glMultiDrawElementsBaseVertex", g_real_glMultiDrawElementsBaseVertex, PFN_glMultiDrawElementsBaseVertex, sil_hk_glMultiDrawElementsBaseVertex)
    HOOK_PROC("glLockArraysEXT", g_real_glLockArraysEXT, PFN_glLockArraysEXT, sil_hk_glLockArraysEXT)
#undef HOOK_PROC

    if (sil_streq(lpszProc, "glArrayElement")) return (PROC)sil_glArrayElement;
    if (sil_streq(lpszProc, "glColorPointer")) return (PROC)sil_glColorPointer;
    if (sil_streq(lpszProc, "glDrawArrays")) return (PROC)sil_glDrawArrays;
    if (sil_streq(lpszProc, "glDrawElements")) return (PROC)sil_glDrawElements;
    if (sil_streq(lpszProc, "glEdgeFlagPointer")) return (PROC)sil_glEdgeFlagPointer;
    if (sil_streq(lpszProc, "glGetIntegerv")) return (PROC)sil_glGetIntegerv;
    if (sil_streq(lpszProc, "glGetPointerv")) return (PROC)sil_glGetPointerv;
    if (sil_streq(lpszProc, "glIndexPointer")) return (PROC)sil_glIndexPointer;
    if (sil_streq(lpszProc, "glInterleavedArrays")) return (PROC)sil_glInterleavedArrays;
    if (sil_streq(lpszProc, "glNormalPointer")) return (PROC)sil_glNormalPointer;
    if (sil_streq(lpszProc, "glPopClientAttrib")) return (PROC)sil_glPopClientAttrib;
    if (sil_streq(lpszProc, "glPushClientAttrib")) return (PROC)sil_glPushClientAttrib;
    if (sil_streq(lpszProc, "glTexCoordPointer")) return (PROC)sil_glTexCoordPointer;
    if (sil_streq(lpszProc, "glVertexPointer")) return (PROC)sil_glVertexPointer;
    if (sil_streq(lpszProc, "wglDeleteContext")) return (PROC)sil_wglDeleteContext;
    if (sil_streq(lpszProc, "wglMakeCurrent")) return (PROC)sil_wglMakeCurrent;

    return p;
}

static void sil_init_lazy_bind(void) {
    char buf[16];
    DWORD len = GetEnvironmentVariableA("SIL_WMGL_LAZY_BIND", buf, sizeof(buf));
    if (len > 0 && buf[0] == '0' && buf[1] == '\0') {
        g_lazyEnabled = FALSE;
        return;
    }
    g_lazyTls = TlsAlloc();
    if (g_lazyTls == TLS_OUT_OF_INDEXES) {
        g_lazyEnabled = FALSE;
    }
}

BOOL WINAPI DllMain(HINSTANCE hinst, DWORD reason, LPVOID reserved) {
    (void)reserved;
    if (reason == DLL_PROCESS_ATTACH) {
        DisableThreadLibraryCalls(hinst);
        sil_install_gamma_hook();
        sil_init_lazy_bind();
    } else if (reason == DLL_PROCESS_DETACH) {
        if (g_lazyTls != TLS_OUT_OF_INDEXES) {
            TlsFree(g_lazyTls);
            g_lazyTls = TLS_OUT_OF_INDEXES;
        }
    }
    return TRUE;
}
