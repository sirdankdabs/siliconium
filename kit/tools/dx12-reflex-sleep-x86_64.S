.text

// Pure static W^X x86_64 trampolines for libdx12-reflex-sleep-x86_64.dylib
// (Rosetta 2 / GPTK 4 D3DMetal.framework x86_64 slice). Zero mmap / MAP_JIT.
//
// Calling conventions verified by objdump on GPTK 4.0b4 D3DMetal x86_64:
//   - _nvapi_QueryInterface, NvAPI_D3D_*, DXGISwapChain::Present1: Microsoft x64
//     (args in rcx, rdx, r8, r9; callee-saved: rbx, rbp, rdi, rsi, r12-r15, xmm6-xmm15).
//   - ngx::FrameGenerator{,MPL}::Evaluate: System V x86_64
//     (args in rdi, rsi, rdx, rcx; callee-saved: rbx, rbp, r12-r15).
//
// External hidden globals from dx12-reflex-sleep.c:
//   _g_dx12_orig_qi_resume       (uint64_t)
//   _g_dx12_x64_get_latency_ok   (uint32_t)
//   _g_dx12_orig_present1_resume (uint64_t)
//   _g_dx12_orig_fg_mpl_resume   (uint64_t)
//   _g_dx12_orig_fg_mtl_resume   (uint64_t)

// ms_abi -> SysV wrapper for NvAPI_D3D_SetSleepMode(rcx=dev, rdx=params).
// Preserves all ms_abi callee-saved regs (rsi, rdi, xmm6..xmm15).
.p2align 4
.globl _dx12_nvapi_set_sleep_mode_ms
_dx12_nvapi_set_sleep_mode_ms:
    pushq %rbp
    movq  %rsp, %rbp
    pushq %rsi
    pushq %rdi
    subq  $0xa0, %rsp
    movaps %xmm6,  0x00(%rsp)
    movaps %xmm7,  0x10(%rsp)
    movaps %xmm8,  0x20(%rsp)
    movaps %xmm9,  0x30(%rsp)
    movaps %xmm10, 0x40(%rsp)
    movaps %xmm11, 0x50(%rsp)
    movaps %xmm12, 0x60(%rsp)
    movaps %xmm13, 0x70(%rsp)
    movaps %xmm14, 0x80(%rsp)
    movaps %xmm15, 0x90(%rsp)
    movq  %rcx, %rdi
    movq  %rdx, %rsi
    callq _dx12_nvapi_set_sleep_mode_c
    movaps 0x90(%rsp), %xmm15
    movaps 0x80(%rsp), %xmm14
    movaps 0x70(%rsp), %xmm13
    movaps 0x60(%rsp), %xmm12
    movaps 0x50(%rsp), %xmm11
    movaps 0x40(%rsp), %xmm10
    movaps 0x30(%rsp), %xmm9
    movaps 0x20(%rsp), %xmm8
    movaps 0x10(%rsp), %xmm7
    movaps 0x00(%rsp), %xmm6
    addq  $0xa0, %rsp
    popq  %rdi
    popq  %rsi
    popq  %rbp
    retq

// ms_abi -> SysV wrapper for NvAPI_D3D_GetSleepStatus(rcx=dev, rdx=params).
.p2align 4
.globl _dx12_nvapi_get_sleep_status_ms
_dx12_nvapi_get_sleep_status_ms:
    pushq %rbp
    movq  %rsp, %rbp
    pushq %rsi
    pushq %rdi
    subq  $0xa0, %rsp
    movaps %xmm6,  0x00(%rsp)
    movaps %xmm7,  0x10(%rsp)
    movaps %xmm8,  0x20(%rsp)
    movaps %xmm9,  0x30(%rsp)
    movaps %xmm10, 0x40(%rsp)
    movaps %xmm11, 0x50(%rsp)
    movaps %xmm12, 0x60(%rsp)
    movaps %xmm13, 0x70(%rsp)
    movaps %xmm14, 0x80(%rsp)
    movaps %xmm15, 0x90(%rsp)
    movq  %rcx, %rdi
    movq  %rdx, %rsi
    callq _dx12_nvapi_get_sleep_status_c
    movaps 0x90(%rsp), %xmm15
    movaps 0x80(%rsp), %xmm14
    movaps 0x70(%rsp), %xmm13
    movaps 0x60(%rsp), %xmm12
    movaps 0x50(%rsp), %xmm11
    movaps 0x40(%rsp), %xmm10
    movaps 0x30(%rsp), %xmm9
    movaps 0x20(%rsp), %xmm8
    movaps 0x10(%rsp), %xmm7
    movaps 0x00(%rsp), %xmm6
    addq  $0xa0, %rsp
    popq  %rdi
    popq  %rsi
    popq  %rbp
    retq

// ms_abi -> SysV wrapper for NvAPI_D3D_Sleep(rcx=dev).
.p2align 4
.globl _dx12_nvapi_sleep_ms
_dx12_nvapi_sleep_ms:
    pushq %rbp
    movq  %rsp, %rbp
    pushq %rsi
    pushq %rdi
    subq  $0xa0, %rsp
    movaps %xmm6,  0x00(%rsp)
    movaps %xmm7,  0x10(%rsp)
    movaps %xmm8,  0x20(%rsp)
    movaps %xmm9,  0x30(%rsp)
    movaps %xmm10, 0x40(%rsp)
    movaps %xmm11, 0x50(%rsp)
    movaps %xmm12, 0x60(%rsp)
    movaps %xmm13, 0x70(%rsp)
    movaps %xmm14, 0x80(%rsp)
    movaps %xmm15, 0x90(%rsp)
    movq  %rcx, %rdi
    callq _dx12_nvapi_sleep_c
    movaps 0x90(%rsp), %xmm15
    movaps 0x80(%rsp), %xmm14
    movaps 0x70(%rsp), %xmm13
    movaps 0x60(%rsp), %xmm12
    movaps 0x50(%rsp), %xmm11
    movaps 0x40(%rsp), %xmm10
    movaps 0x30(%rsp), %xmm9
    movaps 0x20(%rsp), %xmm8
    movaps 0x10(%rsp), %xmm7
    movaps 0x00(%rsp), %xmm6
    addq  $0xa0, %rsp
    popq  %rdi
    popq  %rsi
    popq  %rbp
    retq

// ms_abi -> SysV wrapper for NvAPI_D3D_GetLatency(rcx=dev, rdx=params).
.p2align 4
.globl _dx12_nvapi_get_latency_ms
_dx12_nvapi_get_latency_ms:
    pushq %rbp
    movq  %rsp, %rbp
    pushq %rsi
    pushq %rdi
    subq  $0xa0, %rsp
    movaps %xmm6,  0x00(%rsp)
    movaps %xmm7,  0x10(%rsp)
    movaps %xmm8,  0x20(%rsp)
    movaps %xmm9,  0x30(%rsp)
    movaps %xmm10, 0x40(%rsp)
    movaps %xmm11, 0x50(%rsp)
    movaps %xmm12, 0x60(%rsp)
    movaps %xmm13, 0x70(%rsp)
    movaps %xmm14, 0x80(%rsp)
    movaps %xmm15, 0x90(%rsp)
    movq  %rcx, %rdi
    movq  %rdx, %rsi
    callq _dx12_nvapi_get_latency_c
    movaps 0x90(%rsp), %xmm15
    movaps 0x80(%rsp), %xmm14
    movaps 0x70(%rsp), %xmm13
    movaps 0x60(%rsp), %xmm12
    movaps 0x50(%rsp), %xmm11
    movaps 0x40(%rsp), %xmm10
    movaps 0x30(%rsp), %xmm9
    movaps 0x20(%rsp), %xmm8
    movaps 0x10(%rsp), %xmm7
    movaps 0x00(%rsp), %xmm6
    addq  $0xa0, %rsp
    popq  %rdi
    popq  %rsi
    popq  %rbp
    retq

// Pure static W^X hook for D3DMetal x86_64 _nvapi_QueryInterface (ms_abi, id in ecx).
// Returns our ms_abi wrappers for Reflex IDs (avoiding inline-patching the 3-byte
// NvAPI_D3D_Sleep stub), and relays all other IDs through exact 19-byte prologue.
.p2align 4
.globl _dx12_nvapi_qi_tramp
_dx12_nvapi_qi_tramp:
    cmpl  $0xac1ca9e0, %ecx
    je    .Ldx12_qi_set
    cmpl  $0xaef96ca1, %ecx
    je    .Ldx12_qi_get
    cmpl  $0x852cd1d2, %ecx
    je    .Ldx12_qi_slp
    cmpl  $0x1a587f9c, %ecx
    je    .Ldx12_qi_get_lat_chk
.globl _dx12_nvapi_qi_orig_relay
_dx12_nvapi_qi_orig_relay:
    pushq %r15
    pushq %r14
    pushq %r13
    pushq %r12
    pushq %rsi
    pushq %rdi
    pushq %rbp
    pushq %rbx
    subq  $0xd8, %rsp
    jmpq  *_g_dx12_orig_qi_resume(%rip)
.Ldx12_qi_set:
    leaq  _dx12_nvapi_set_sleep_mode_ms(%rip), %rax
    retq
.Ldx12_qi_get:
    leaq  _dx12_nvapi_get_sleep_status_ms(%rip), %rax
    retq
.Ldx12_qi_slp:
    leaq  _dx12_nvapi_sleep_ms(%rip), %rax
    retq
.Ldx12_qi_get_lat_chk:
    cmpl  $0, _g_dx12_x64_get_latency_ok(%rip)
    je    _dx12_nvapi_qi_orig_relay
    leaq  _dx12_nvapi_get_latency_ms(%rip), %rax
    retq

// Pure static W^X relay for D3DMetal x86_64 DXGISwapChain::Present1 (ms_abi).
// Exact 19-byte verified prologue (push r15..rbx; sub rsp, 0x188) -> orig+19.
.p2align 4
.globl _dx12_present1_orig_relay
_dx12_present1_orig_relay:
    pushq %r15
    pushq %r14
    pushq %r13
    pushq %r12
    pushq %rsi
    pushq %rdi
    pushq %rbp
    pushq %rbx
    subq  $0x188, %rsp
    jmpq  *_g_dx12_orig_present1_resume(%rip)

// Pre-Present1 telemetry + Post-Present1 tail pacing trampoline
// (ms_abi: rcx=this, edx=sync, r8d=flags, r9=params).
// Records Present1 entry timestamp (zero sleep before submission), runs original
// Present1 first (with 32-byte ms_abi shadow space, 16-byte aligned rsp),
// preserves exact HRESULT (rax) and all ms_abi callee-saved regs (incl. xmm6..xmm15),
// and skips DXGI_PRESENT_TEST (r8d & 1).
.p2align 4
.globl _dx12_present1_tramp
_dx12_present1_tramp:
    pushq %rbp
    movq  %rsp, %rbp
    pushq %rbx
    pushq %rsi
    pushq %rdi
    subq  $0xe8, %rsp
    movl  %r8d, %ebx
    movq  $0, 0xe0(%rsp)
    testb $1, %bl
    jnz   .Ldx12_p1_skip_head
    movq  %rcx, 0xc0(%rsp)
    movq  %rdx, 0xc8(%rsp)
    movq  %r8,  0xd0(%rsp)
    movq  %r9,  0xd8(%rsp)
    movaps %xmm6,  0x20(%rsp)
    movaps %xmm7,  0x30(%rsp)
    movaps %xmm8,  0x40(%rsp)
    movaps %xmm9,  0x50(%rsp)
    movaps %xmm10, 0x60(%rsp)
    movaps %xmm11, 0x70(%rsp)
    movaps %xmm12, 0x80(%rsp)
    movaps %xmm13, 0x90(%rsp)
    movaps %xmm14, 0xa0(%rsp)
    movaps %xmm15, 0xb0(%rsp)
    callq _dx12_reflex_present_head_c
    movq  %rax, 0xe0(%rsp)
    movaps 0xb0(%rsp), %xmm15
    movaps 0xa0(%rsp), %xmm14
    movaps 0x90(%rsp), %xmm13
    movaps 0x80(%rsp), %xmm12
    movaps 0x70(%rsp), %xmm11
    movaps 0x60(%rsp), %xmm10
    movaps 0x50(%rsp), %xmm9
    movaps 0x40(%rsp), %xmm8
    movaps 0x30(%rsp), %xmm7
    movaps 0x20(%rsp), %xmm6
    movq  0xd8(%rsp), %r9
    movq  0xd0(%rsp), %r8
    movq  0xc8(%rsp), %rdx
    movq  0xc0(%rsp), %rcx
.Ldx12_p1_skip_head:
    callq _dx12_present1_orig_relay
    testb $1, %bl
    jnz   .Ldx12_p1_skip_pace
    movq  %rax, 0xc0(%rsp)
    movaps %xmm6,  0x20(%rsp)
    movaps %xmm7,  0x30(%rsp)
    movaps %xmm8,  0x40(%rsp)
    movaps %xmm9,  0x50(%rsp)
    movaps %xmm10, 0x60(%rsp)
    movaps %xmm11, 0x70(%rsp)
    movaps %xmm12, 0x80(%rsp)
    movaps %xmm13, 0x90(%rsp)
    movaps %xmm14, 0xa0(%rsp)
    movaps %xmm15, 0xb0(%rsp)
    movq  0xe0(%rsp), %rdi
    movl  %eax, %esi
    callq _dx12_reflex_present_tail_c
    movaps 0xb0(%rsp), %xmm15
    movaps 0xa0(%rsp), %xmm14
    movaps 0x90(%rsp), %xmm13
    movaps 0x80(%rsp), %xmm12
    movaps 0x70(%rsp), %xmm11
    movaps 0x60(%rsp), %xmm10
    movaps 0x50(%rsp), %xmm9
    movaps 0x40(%rsp), %xmm8
    movaps 0x30(%rsp), %xmm7
    movaps 0x20(%rsp), %xmm6
    movq  0xc0(%rsp), %rax
.Ldx12_p1_skip_pace:
    addq  $0xe8, %rsp
    popq  %rdi
    popq  %rsi
    popq  %rbx
    popq  %rbp
    retq

// Metal 4 FG yield hook: x86_64 ngx::FrameGeneratorMPL::Evaluate (SysV ABI).
// Records FG timestamp then tail-jumps into exact 17-byte verified prologue -> orig+17.
.p2align 4
.globl _dx12_fg_mpl_tramp
_dx12_fg_mpl_tramp:
    pushq %rdi
    pushq %rsi
    pushq %rdx
    pushq %rcx
    pushq %r8
    pushq %r9
    subq  $8, %rsp
    callq _dx12_reflex_note_fg_c
    addq  $8, %rsp
    popq  %r9
    popq  %r8
    popq  %rcx
    popq  %rdx
    popq  %rsi
    popq  %rdi
.globl _dx12_fg_mpl_orig_relay
_dx12_fg_mpl_orig_relay:
    pushq %rbp
    pushq %r15
    pushq %r14
    pushq %r13
    pushq %r12
    pushq %rbx
    subq  $0x2d8, %rsp
    jmpq  *_g_dx12_orig_fg_mpl_resume(%rip)

// Metal 3 FG yield hook: x86_64 ngx::FrameGenerator::Evaluate (SysV ABI).
// Records FG timestamp then tail-jumps into exact 17-byte verified prologue -> orig+17.
.p2align 4
.globl _dx12_fg_mtl_tramp
_dx12_fg_mtl_tramp:
    pushq %rdi
    pushq %rsi
    pushq %rdx
    pushq %rcx
    pushq %r8
    pushq %r9
    subq  $8, %rsp
    callq _dx12_reflex_note_fg_c
    addq  $8, %rsp
    popq  %r9
    popq  %r8
    popq  %rcx
    popq  %rdx
    popq  %rsi
    popq  %rdi
.globl _dx12_fg_mtl_orig_relay
_dx12_fg_mtl_orig_relay:
    pushq %rbp
    pushq %r15
    pushq %r14
    pushq %r13
    pushq %r12
    pushq %rbx
    subq  $0x388, %rsp
    jmpq  *_g_dx12_orig_fg_mtl_resume(%rip)
