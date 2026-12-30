.text

// External globals from mw4-runtime-arm64.c:
//   _g_mw4_rt_orig_compile_resume   (uint64_t)
//   _g_mw4_rt_usr1_restore_ret      (uint64_t)
//   _g_mw4_rt_libca_3558_ret        (uint64_t)
//   _g_mw4_rt_is_emulated_code      (uint64_t)
//   _g_mw4_rt_restore_ctx_direct    (uint64_t)
//   _g_mw4_rt_restore_ctx_emul      (uint64_t)
//   _g_mw4_rt_usr1_stack_fix_hits   (uint32_t)
//   _g_mw4_rt_orig_show_win_resume  (uint64_t)
//   _g_mw4_rt_dxgi_c1_resume        (uint64_t)
//   _g_mw4_rt_dxgi_c2_resume        (uint64_t)
//   _g_mw4_rt_dxgi_qvmi_resume      (uint64_t)
//   _g_mw4_rt_nvapi_vidmem_resume   (uint64_t)
//   _g_mw4_rt_cfs_resume                 (uint64_t)
//   _g_mw4_rt_dxil2air_convert_resume    (uint64_t)
//   _g_mw4_rt_tex_write_resume           (uint64_t)
//   _g_mw4_rt_airbuilder_convert_resume  (uint64_t)

// Hook 1: Pure static W^X trampoline for D3DMetal D3DMStageCache::CompileAndLinkStage.
// Preserves x0..x8, x18 (Windows TEB), x29, x30 across _mw4_rt_stage_bc_apply_c(IRCompiler*, stage),
// then replays the exact 4 verified prologue words (0xd10283ff, 0xa90567fa, 0xa9065ff8, 0xa90757f6)
// and branches to orig+16 via x16. Zero mmap / zero MAP_JIT.
.p2align 4
.globl _mw4_rt_stage_bc_tramp
_mw4_rt_stage_bc_tramp:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x0,  x1,  [sp, #16]
    stp x2,  x3,  [sp, #32]
    stp x4,  x5,  [sp, #48]
    stp x6,  x7,  [sp, #64]
    stp x8,  x18, [sp, #80]
    mov x0,  x1
    mov w1,  w4
    bl  _mw4_rt_stage_bc_apply_c
    ldp x8,  x18, [sp, #80]
    ldp x6,  x7,  [sp, #64]
    ldp x4,  x5,  [sp, #48]
    ldp x2,  x3,  [sp, #32]
    ldp x0,  x1,  [sp, #16]
    ldp x29, x30, [sp], #112
    sub sp,  sp,  #0xa0
    stp x26, x25, [sp, #0x50]
    stp x24, x23, [sp, #0x60]
    stp x22, x21, [sp, #0x70]
    adrp x16, _g_mw4_rt_orig_compile_resume@PAGE
    ldr  x16, [x16, _g_mw4_rt_orig_compile_resume@PAGEOFF]
    br   x16

// Hook 3: Async-signal-safe guard for ntdll.so _restore_context (+0x1c).
// When SIGUSR1 parks an x86-64 thread via libcrossarchitecture.so (amd64_ctx != NULL),
// libcrossarchitecture restores x86 state directly from ucontext/amd64_ctx and never
// runs KiRestoreEmulatedContext. Skipping _restore_context's 0x390-byte copy onto
// (ctx->Sp & ~0xf) - 0x390 prevents corrupting live guest Windows stack frames.
.p2align 4
.globl _mw4_rt_restore_context_check_tramp
_mw4_rt_restore_context_check_tramp:
    ldr  x9, [x29, #8]
    and  x9, x9, #0xffffffffffff
    adrp x10, _g_mw4_rt_usr1_restore_ret@PAGE
    ldr  x10, [x10, _g_mw4_rt_usr1_restore_ret@PAGEOFF]
    cmp  x9, x10
    b.ne Lmw4_rc_normal

    ldr  x9, [x29]
    cbz  x9, Lmw4_rc_normal
    ldr  x10, [x9, #8]
    and  x10, x10, #0xffffffffffff
    adrp x11, _g_mw4_rt_libca_3558_ret@PAGE
    ldr  x11, [x11, _g_mw4_rt_libca_3558_ret@PAGEOFF]
    cmp  x10, x11
    b.ne Lmw4_rc_normal

    ldur x10, [x9, #-0x10]
    cbz  x10, Lmw4_rc_normal

    adrp x10, _g_mw4_rt_usr1_stack_fix_hits@PAGE
    add  x10, x10, _g_mw4_rt_usr1_stack_fix_hits@PAGEOFF
Lmw4_rc_inc:
    ldxr  w11, [x10]
    add   w11, w11, #1
    stxr  w12, w11, [x10]
    cbnz  w12, Lmw4_rc_inc

    ldr  x8, [x21, #0x100]
    adrp x16, _g_mw4_rt_restore_ctx_direct@PAGE
    ldr  x16, [x16, _g_mw4_rt_restore_ctx_direct@PAGEOFF]
    br   x16

Lmw4_rc_normal:
    ldr  x0, [x21, #0x108]
    adrp x16, _g_mw4_rt_is_emulated_code@PAGE
    ldr  x16, [x16, _g_mw4_rt_is_emulated_code@PAGEOFF]
    blr  x16
    ldr  x8, [x21, #0x100]
    cbz  w0, Lmw4_rc_go_direct
    adrp x16, _g_mw4_rt_restore_ctx_emul@PAGE
    ldr  x16, [x16, _g_mw4_rt_restore_ctx_emul@PAGEOFF]
    br   x16
Lmw4_rc_go_direct:
    adrp x16, _g_mw4_rt_restore_ctx_direct@PAGE
    ldr  x16, [x16, _g_mw4_rt_restore_ctx_direct@PAGEOFF]
    br   x16

// Hook 4: Pure static W^X relay + post-call trampoline for win32u.so _NtUserShowWindow.
// Replays the exact 4 verified Wine 12 arm64 prologue words (0xa9bc5ff8, 0xa90157f6,
// 0xa9024ff4, 0xa9037bfd) then resumes at orig+16. Zero mmap / zero MAP_JIT.
.p2align 4
.globl _mw4_rt_show_window_orig_relay
_mw4_rt_show_window_orig_relay:
    stp x24, x23, [sp, #-0x40]!
    stp x22, x21, [sp, #0x10]
    stp x20, x19, [sp, #0x20]
    stp x29, x30, [sp, #0x30]
    adrp x16, _g_mw4_rt_orig_show_win_resume@PAGE
    ldr  x16, [x16, _g_mw4_rt_orig_show_win_resume@PAGEOFF]
    br   x16

.p2align 4
.globl _mw4_rt_show_window_tramp
_mw4_rt_show_window_tramp:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x0,  x1,  [sp, #16]
    str x18, [sp, #32]
    bl  _mw4_rt_show_window_orig_relay
    str x0,  [sp, #40]
    ldp x0,  x1,  [sp, #16]
    bl  _mw4_rt_post_show_window_c
    ldr x0,  [sp, #40]
    ldr x18, [sp, #32]
    ldp x29, x30, [sp], #48
    ret

// Hook 5a: Pure static W^X trampoline for D3DMetal DXGIAdapter::DXGIAdapter (C1).
// Displaced 4 prologue words:
//   0xd10203ff  sub sp, sp, #0x80
//   0xa9026ffc  stp x28, x27, [sp, #0x20]
//   0xa90367fa  stp x26, x25, [sp, #0x30]
//   0xa9045ff8  stp x24, x23, [sp, #0x40]
// Runs original constructor, then clamps [this+0x1c0] DedicatedVideoMemory and
// [this+0x1d0] SharedSystemMemory via _mw4_rt_clamp_dxgi_adapter(this).
.p2align 4
.globl _mw4_rt_dxgi_ctor_c1_tramp
_mw4_rt_dxgi_ctor_c1_tramp:
    stp  x29, x30, [sp, #-32]!
    str  x18, [sp, #16]
    mov  x29, sp
    bl   Lmw4_dxgi_ctor_c1_orig
    bl   _mw4_rt_clamp_dxgi_adapter
    ldr  x18, [sp, #16]
    ldp  x29, x30, [sp], #32
    ret

.p2align 4
Lmw4_dxgi_ctor_c1_orig:
    sub  sp,  sp,  #0x80
    stp  x28, x27, [sp, #0x20]
    stp  x26, x25, [sp, #0x30]
    stp  x24, x23, [sp, #0x40]
    adrp x16, _g_mw4_rt_dxgi_c1_resume@PAGE
    ldr  x16, [x16, _g_mw4_rt_dxgi_c1_resume@PAGEOFF]
    br   x16

// Hook 5b: Pure static W^X trampoline for D3DMetal DXGIAdapter::DXGIAdapter (C2).
// Displaced 4 prologue words:
//   0xd101c3ff  sub sp, sp, #0x70
//   0xa90267fa  stp x26, x25, [sp, #0x20]
//   0xa9035ff8  stp x24, x23, [sp, #0x30]
//   0xa90457f6  stp x22, x21, [sp, #0x40]
.p2align 4
.globl _mw4_rt_dxgi_ctor_c2_tramp
_mw4_rt_dxgi_ctor_c2_tramp:
    stp  x29, x30, [sp, #-32]!
    str  x18, [sp, #16]
    mov  x29, sp
    bl   Lmw4_dxgi_ctor_c2_orig
    bl   _mw4_rt_clamp_dxgi_adapter
    ldr  x18, [sp, #16]
    ldp  x29, x30, [sp], #32
    ret

.p2align 4
Lmw4_dxgi_ctor_c2_orig:
    sub  sp,  sp,  #0x70
    stp  x26, x25, [sp, #0x20]
    stp  x24, x23, [sp, #0x30]
    stp  x22, x21, [sp, #0x40]
    adrp x16, _g_mw4_rt_dxgi_c2_resume@PAGE
    ldr  x16, [x16, _g_mw4_rt_dxgi_c2_resume@PAGEOFF]
    br   x16

// Hook 5c: Pure static W^X trampoline for D3DMetal DXGIAdapter::QueryVideoMemoryInfo.
// Displaced 4 prologue words:
//   0xf81c0ff2  str x18, [sp, #-0x40]!
//   0xa90157f6  stp x22, x21, [sp, #0x10]
//   0xa9024ff4  stp x20, x19, [sp, #0x20]
//   0xa9037bfd  stp x29, x30, [sp, #0x30]
// Preserves x18 (TEB) and runs pressure-adaptive Budget clamping on return.
.p2align 4
.globl _mw4_rt_dxgi_query_vram_tramp
_mw4_rt_dxgi_query_vram_tramp:
    stp  x29, x30, [sp, #-48]!
    stp  x19, x20, [sp, #16]
    stp  x21, x18, [sp, #32]
    mov  x29, sp
    mov  x19, x0
    mov  w20, w2
    mov  x21, x3
    bl   Lmw4_dxgi_query_vram_orig
    mov  x3,  x0
    mov  x0,  x19
    mov  w1,  w20
    mov  x2,  x21
    bl   _mw4_rt_post_query_vram
    ldp  x21, x18, [sp, #32]
    ldp  x19, x20, [sp, #16]
    ldp  x29, x30, [sp], #48
    ret

.p2align 4
Lmw4_dxgi_query_vram_orig:
    str  x18, [sp, #-0x40]!
    stp  x22, x21, [sp, #0x10]
    stp  x20, x19, [sp, #0x20]
    stp  x29, x30, [sp, #0x30]
    adrp x16, _g_mw4_rt_dxgi_qvmi_resume@PAGE
    ldr  x16, [x16, _g_mw4_rt_dxgi_qvmi_resume@PAGEOFF]
    br   x16

// Hook 5d: Pure static W^X trampoline for D3DMetal nvapi::NvAPI_D3D12_QueryCpuVisibleVidmem.
// Displaced 4 prologue words:
//   0xd10143ff  sub sp, sp, #0x50
//   0xf9000bf2  str x18, [sp, #0x10]
//   0xa90257f6  stp x22, x21, [sp, #0x20]
//   0xa9034ff4  stp x20, x19, [sp, #0x30]
.p2align 4
.globl _mw4_rt_nvapi_vidmem_tramp
_mw4_rt_nvapi_vidmem_tramp:
    stp  x29, x30, [sp, #-48]!
    stp  x19, x20, [sp, #16]
    str  x18, [sp, #32]
    mov  x29, sp
    mov  x19, x1
    mov  x20, x2
    bl   Lmw4_nvapi_vidmem_orig
    mov  w2,  w0
    mov  x0,  x19
    mov  x1,  x20
    bl   _mw4_rt_post_nvapi_vidmem
    ldr  x18, [sp, #32]
    ldp  x19, x20, [sp, #16]
    ldp  x29, x30, [sp], #48
    ret

.p2align 4
Lmw4_nvapi_vidmem_orig:
    sub  sp,  sp,  #0x50
    str  x18, [sp, #0x10]
    stp  x22, x21, [sp, #0x20]
    stp  x20, x19, [sp, #0x30]
    adrp x16, _g_mw4_rt_nvapi_vidmem_resume@PAGE
    ldr  x16, [x16, _g_mw4_rt_nvapi_vidmem_resume@PAGEOFF]
    br   x16

// Hook 7: Pure static W^X trampoline + relay for D3DMetal D3D12Device::CheckFeatureSupport.
// Displaced 4 prologue words at 0x57910..0x5791c:
//   0xaa0003e8  mov  x8, x0
//   0x52800ae0  mov  w0, #0x57
//   0x72b000e0  movk w0, #0x8007, lsl #16
//   0xb4003402  cbz  x2, 0x57f9c (PC-relative branch to ret; re-encoded locally in Lmw4_cfs_orig)
// Preserves callee-saved regs + x0..x3 (dev, feat, data, sz) + x18 (Windows TEB)
// around both the original call and _mw4_rt_post_check_feature_support.
.p2align 4
.globl _mw4_rt_cfs_tramp
_mw4_rt_cfs_tramp:
    stp  x29, x30, [sp, #-64]!
    stp  x19, x20, [sp, #16]
    stp  x21, x22, [sp, #32]
    str  x18, [sp, #48]
    mov  x29, sp
    mov  x19, x0
    mov  w20, w1
    mov  x21, x2
    mov  w22, w3
    bl   Lmw4_cfs_orig
    ldr  x18, [sp, #48]
    mov  w4,  w0
    mov  x0,  x19
    mov  w1,  w20
    mov  x2,  x21
    mov  w3,  w22
    bl   _mw4_rt_post_check_feature_support
    ldr  x18, [sp, #48]
    ldp  x21, x22, [sp, #32]
    ldp  x19, x20, [sp, #16]
    ldp  x29, x30, [sp], #64
    ret

.p2align 4
Lmw4_cfs_orig:
    mov  x8, x0
    mov  w0, #0x57
    movk w0, #0x8007, lsl #16
    cbz  x2, Lcap_null_ret
    adrp x16, _g_mw4_rt_cfs_resume@PAGE
    ldr  x16, [x16, _g_mw4_rt_cfs_resume@PAGEOFF]
    br   x16
Lcap_null_ret:
    ret

// Hook 8/9a: Pure static W^X entry/exit trampoline for libmetalirconverter
// DXIL2AIR::convert (0x0efed8).
// Displaced 4 prologue words:
//   0xa9ba6ffc  stp x28, x27, [sp, #-0x60]!
//   0xa90167fa  stp x26, x25, [sp, #0x10]
//   0xa9025ff8  stp x24, x23, [sp, #0x20]
//   0xa90357f6  stp x22, x21, [sp, #0x30]
// Resets/saves per-thread shader classification + write_texture_3d tracking on
// entry and restores cleanly on exit, preserving x0..x8 and x18 (Windows TEB).
.p2align 4
.globl _mw4_rt_dxil2air_convert_tramp
_mw4_rt_dxil2air_convert_tramp:
    stp  x29, x30, [sp, #-112]!
    mov  x29, sp
    stp  x19, x20, [sp, #16]
    stp  x0,  x1,  [sp, #32]
    stp  x2,  x3,  [sp, #48]
    stp  x4,  x5,  [sp, #64]
    stp  x6,  x7,  [sp, #80]
    stp  x8,  x18, [sp, #96]
    bl   _mw4_rt_dxil2air_convert_enter
    mov  x19, x0
    ldp  x8,  x18, [sp, #96]
    ldp  x6,  x7,  [sp, #80]
    ldp  x4,  x5,  [sp, #64]
    ldp  x2,  x3,  [sp, #48]
    ldp  x0,  x1,  [sp, #32]
    bl   Lmw4_dxil2air_convert_orig
    mov  x20, x0
    ldr  x18, [sp, #104]
    mov  x0,  x19
    bl   _mw4_rt_dxil2air_convert_exit
    mov  x0,  x20
    ldr  x18, [sp, #104]
    ldp  x19, x20, [sp, #16]
    ldp  x29, x30, [sp], #112
    ret

.p2align 4
Lmw4_dxil2air_convert_orig:
    stp  x28, x27, [sp, #-0x60]!
    stp  x26, x25, [sp, #0x10]
    stp  x24, x23, [sp, #0x20]
    stp  x22, x21, [sp, #0x30]
    adrp x16, _g_mw4_rt_dxil2air_convert_resume@PAGE
    ldr  x16, [x16, _g_mw4_rt_dxil2air_convert_resume@PAGEOFF]
    br   x16

// Hook 8b: Pure static W^X trampoline for libmetalirconverter
// AIRBuilder::patchTextureWriteCore (0x0c4ff4).
// Displaced 4 prologue words:
//   0xd10603ff  sub sp, sp, #0x180
//   0xa9126ffc  stp x28, x27, [sp, #0x120]
//   0xa91367fa  stp x26, x25, [sp, #0x130]
//   0xa9145ff8  stp x24, x23, [sp, #0x140]
// Fast-path checks TexWriteInfo (x5) -> Resource* (+0x58) -> ResourceKind (+0x64) == 4
// (DXIL::ResourceKind::Texture3D) and records TLS flag only for 3D texture writes.
.p2align 4
.globl _mw4_rt_tex_write_core_tramp
_mw4_rt_tex_write_core_tramp:
    cbz  x5,  Lmw4_twc_orig
    ldr  x9,  [x5, #0x58]
    cbz  x9,  Lmw4_twc_orig
    ldrb w9,  [x9, #0x64]
    cmp  w9,  #4
    b.ne Lmw4_twc_orig
    stp  x29, x30, [sp, #-112]!
    mov  x29, sp
    stp  x0,  x1,  [sp, #16]
    stp  x2,  x3,  [sp, #32]
    stp  x4,  x5,  [sp, #48]
    stp  x6,  x7,  [sp, #64]
    stp  x8,  x18, [sp, #80]
    bl   _mw4_rt_mark_wrote_tex3d_c
    ldp  x8,  x18, [sp, #80]
    ldp  x6,  x7,  [sp, #64]
    ldp  x4,  x5,  [sp, #48]
    ldp  x2,  x3,  [sp, #32]
    ldp  x0,  x1,  [sp, #16]
    ldp  x29, x30, [sp], #112
Lmw4_twc_orig:
    sub  sp,  sp,  #0x180
    stp  x28, x27, [sp, #0x120]
    stp  x26, x25, [sp, #0x130]
    stp  x24, x23, [sp, #0x140]
    adrp x16, _g_mw4_rt_tex_write_resume@PAGE
    ldr  x16, [x16, _g_mw4_rt_tex_write_resume@PAGEOFF]
    br   x16

// Hook 8/9c: Pure static W^X post-call trampoline for libmetalirconverter
// AIRBuilder::convert (0x02a408).
// Displaced 4 prologue words:
//   0x6db733ed  stp d13, d12, [sp, #-0x90]!
//   0x6d012beb  stp d11, d10, [sp, #0x10]
//   0x6d0223e9  stp d9,  d8,  [sp, #0x20]
//   0xa9036ffc  stp x28, x27, [sp, #0x30]
// Runs original AIRBuilder::convert, then invokes _mw4_rt_post_airbuilder_convert_c
// on the finalized in-memory AIR llvm::Module before WriteAIRBitcodeToFile/assemble.
.p2align 4
.globl _mw4_rt_airbuilder_convert_tramp
_mw4_rt_airbuilder_convert_tramp:
    stp  x29, x30, [sp, #-48]!
    stp  x19, x20, [sp, #16]
    str  x18, [sp, #32]
    mov  x29, sp
    mov  x19, x0
    bl   Lmw4_airbuilder_convert_orig
    mov  x20, x0
    ldr  x18, [sp, #32]
    mov  x0,  x19
    mov  w1,  w20
    bl   _mw4_rt_post_airbuilder_convert_c
    mov  x0,  x20
    ldr  x18, [sp, #32]
    ldp  x19, x20, [sp, #16]
    ldp  x29, x30, [sp], #48
    ret

.p2align 4
Lmw4_airbuilder_convert_orig:
    stp  d13, d12, [sp, #-0x90]!
    stp  d11, d10, [sp, #0x10]
    stp  d9,  d8,  [sp, #0x20]
    stp  x28, x27, [sp, #0x30]
    adrp x16, _g_mw4_rt_airbuilder_convert_resume@PAGE
    ldr  x16, [x16, _g_mw4_rt_airbuilder_convert_resume@PAGEOFF]
    br   x16
