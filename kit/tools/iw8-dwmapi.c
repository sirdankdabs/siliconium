/* Siliconium: dwmapi.dll / hid.dll VEH shim for Call of Duty: Modern Warfare
 * (2019) via IW8-Mod (ModernWarfare.exe only: iw8mod.sh installs both inside
 * prefix-iw8 as system32\{dwmapi,hid}.dll beside Wine's own copies as
 * {dwmapi,hid}_wine.dll, without modifying a single byte of the game folder).
 *
 * Fixes diagnosed 2026-12-08 on Apple Silicon (Rosetta 2 + Apple D3DMetal):
 * 1. EXCEPTION_ILLEGAL_INSTRUCTION (0xC000001D) on register-form HINT_NOP:
 *    ModernWarfare.exe emits multi-byte HINT_NOP encodings (0F 18..1F / 0F 0D,
 *    e.g. 0F 1F C0..C3) that Rosetta 2 rejects with SIGILL. The VEH decodes
 *    the exact instruction length and advances ContextRecord->Rip.
 * 2. EXCEPTION_INT_DIVIDE_BY_ZERO (0xC0000094) after D3DMetal timestamp query:
 *    Apple D3DMetal does not implement D3D12_QUERY_TYPE_TIMESTAMP and returns
 *    0 for ID3D12CommandQueue::GetTimestampFrequency(), causing IW8's GPU
 *    timing path (e.g. 0x145FB4A77 on v1.44) to execute DIV/IDIV by 0. The
 *    VEH decodes the faulting F6/F7 (/6 or /7) DIV/IDIV instruction, zeroes
 *    the quotient/remainder registers (RAX/RDX), and advances Rip past it.
 *
 * Build:
 *   x86_64-w64-mingw32-gcc -shared -O2 -s -nostdlib -Wl,--entry,DllMain \
 *     -o kit/payload/steam/iw8-dwmapi.dll kit/tools/iw8-dwmapi.c \
 *     kit/tools/iw8-dwmapi.def -lkernel32
 *   x86_64-w64-mingw32-gcc -shared -O2 -s -nostdlib -Wl,--entry,DllMain \
 *     -o kit/payload/steam/iw8-hid.dll kit/tools/iw8-dwmapi.c \
 *     kit/tools/iw8-hid.def -lkernel32
 */
#include <windows.h>
#include <stdint.h>

/* Decode ModRM + optional SIB + displacement starting at p[i]. Returns new i. */
static int decode_modrm(const uint8_t *p, int i)
{
    uint8_t modrm = p[i++];
    uint8_t mod = (modrm >> 6) & 3;
    uint8_t rm  = modrm & 7;
    if (mod == 3)
        return i;
    if (rm == 4)
    {
        uint8_t sib = p[i++];
        if (mod == 0 && (sib & 7) == 5)
            i += 4;
    }
    else if (mod == 0 && rm == 5)
    {
        i += 4;
    }
    if (mod == 1)
        i += 1;
    else if (mod == 2)
        i += 4;
    return i;
}

/* Decode x86-64 HINT_NOP (0F 18..1F, 0F 0D) instruction length in bytes,
 * including legacy prefixes, optional REX prefix, ModRM, SIB, and displacement.
 * Returns 0 if the bytes at p are not a HINT_NOP/PREFETCH encoding. */
static int decode_hint_nop(const uint8_t *p)
{
    int i = 0;

    /* Legacy prefixes (operand/address size, segment overrides, LOCK/REP) */
    while (i < 10)
    {
        uint8_t b = p[i];
        if (b == 0x66 || b == 0x67 || b == 0xF0 || b == 0xF2 || b == 0xF3 ||
            b == 0x26 || b == 0x2E || b == 0x36 || b == 0x3E || b == 0x64 || b == 0x65)
            i++;
        else
            break;
    }

    /* Optional REX prefix (0x40..0x4F) */
    if ((p[i] & 0xF0) == 0x40)
        i++;

    /* Two-byte opcode: 0F 18..1F (HINT_NOP / NOP r/m / PREFETCH) or 0F 0D */
    if (p[i] != 0x0F)
        return 0;
    uint8_t op2 = p[i + 1];
    if (!((op2 >= 0x18 && op2 <= 0x1F) || op2 == 0x0D))
        return 0;
    i += 2;

    return decode_modrm(p, i);
}

/* Decode x86-64 DIV / IDIV (F6 /6, F6 /7, F7 /6, F7 /7) instruction length.
 * Sets *op_kind: 1 = 8-bit (F6), 2 = 16-bit (66 F7), 3 = 32/64-bit (F7).
 * Returns 0 if the bytes at p are not DIV or IDIV. */
static int decode_div_idiv(const uint8_t *p, int *op_kind)
{
    int i = 0;
    int has_66 = 0;
    int has_rex_w = 0;

    while (i < 10)
    {
        uint8_t b = p[i];
        if (b == 0x66) { has_66 = 1; i++; }
        else if (b == 0x67 || b == 0xF0 || b == 0xF2 || b == 0xF3 ||
                 b == 0x26 || b == 0x2E || b == 0x36 || b == 0x3E || b == 0x64 || b == 0x65)
            i++;
        else
            break;
    }

    if ((p[i] & 0xF0) == 0x40)
    {
        if (p[i] & 0x08) has_rex_w = 1;
        i++;
    }

    uint8_t op = p[i];
    if (op != 0xF6 && op != 0xF7)
        return 0;
    uint8_t reg = (p[i + 1] >> 3) & 7;
    if (reg != 6 && reg != 7)
        return 0;
    i++;

    if (op == 0xF6)
        *op_kind = 1;
    else if (has_66 && !has_rex_w)
        *op_kind = 2;
    else
        *op_kind = 3;

    return decode_modrm(p, i);
}

static LONG CALLBACK iw8_nop_veh(PEXCEPTION_POINTERS ep)
{
    if (!ep || !ep->ExceptionRecord || !ep->ContextRecord)
        return EXCEPTION_CONTINUE_SEARCH;

    DWORD code = ep->ExceptionRecord->ExceptionCode;
    const uint8_t *p = (const uint8_t *)(uintptr_t)ep->ContextRecord->Rip;

    if (code == EXCEPTION_ILLEGAL_INSTRUCTION)
    {
        int len = decode_hint_nop(p);
        if (len > 0)
        {
            ep->ContextRecord->Rip += (uint64_t)len;
            return EXCEPTION_CONTINUE_EXECUTION;
        }
    }
    else if (code == EXCEPTION_INT_DIVIDE_BY_ZERO)
    {
        int op_kind = 0;
        int len = decode_div_idiv(p, &op_kind);
        if (len > 0)
        {
            if (op_kind == 1)
            {
                ep->ContextRecord->Rax &= ~0xFFFFULL;
            }
            else if (op_kind == 2)
            {
                ep->ContextRecord->Rax &= ~0xFFFFULL;
                ep->ContextRecord->Rdx &= ~0xFFFFULL;
            }
            else
            {
                ep->ContextRecord->Rax = 0;
                ep->ContextRecord->Rdx = 0;
            }
            ep->ContextRecord->Rip += (uint64_t)len;
            return EXCEPTION_CONTINUE_EXECUTION;
        }
    }
    return EXCEPTION_CONTINUE_SEARCH;
}

BOOL WINAPI DllMain(HINSTANCE inst, DWORD reason, LPVOID reserved)
{
    if (reason == DLL_PROCESS_ATTACH)
    {
        HMODULE self;
        DisableThreadLibraryCalls(inst);
        /* Pin this DLL for the process lifetime so the VEH stays valid. */
        GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_PIN,
                           (LPCSTR)iw8_nop_veh, &self);
        AddVectoredExceptionHandler(1, iw8_nop_veh);
    }
    return TRUE;
}
