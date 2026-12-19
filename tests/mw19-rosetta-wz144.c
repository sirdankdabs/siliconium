/* Live Rosetta 2 x86_64 runtime tests for Verdansk 1.44 (wz144) Havok and
 * Mem_Paged signal guards in kit/tools/mw19-rosetta-nop.c.
 * Run via tests/mw19-rosetta-wz144.sh (injects the compiled dylib into an
 * x86_64 binary named ModernWarfare.exe). No Wine or game files required. */
#include <assert.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <setjmp.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#ifndef __x86_64__
#error Run this x86_64 fixture through tests/mw19-rosetta-wz144.sh
#endif

static const uint64_t kSentinel = 0xCAFEBABE12345678ULL;
static const uint64_t kMemPagedVal = 0xDEADBEEF55AA1122ULL;

static sigjmp_buf g_jb;
static volatile sig_atomic_t g_in_expect = 0;
static volatile sig_atomic_t g_app_segv = 0;
static volatile sig_atomic_t g_app_bus = 0;
static volatile sig_atomic_t g_app_ill = 0;
static volatile sig_atomic_t g_last_sig = 0;

static void app_fault_handler(int sig, siginfo_t *info, void *uap)
{
    (void)info;
    (void)uap;
    g_last_sig = sig;
    if (sig == SIGSEGV) g_app_segv++;
    else if (sig == SIGBUS) g_app_bus++;
    else if (sig == SIGILL) g_app_ill++;
    if (g_in_expect) {
        g_in_expect = 0;
        siglongjmp(g_jb, sig);
    }
    _exit(99);
}

static uint64_t call_havok_case_a(const void *entry, uint64_t r14_val)
{
    uint64_t ret = 0;
    uint64_t rsp_before = 0, rsp_after = 0;
    __asm__ volatile(
        "movq %%rsp, %[sb]\n\t"
        "pushq %%r14\n\t"
        "subq $0x80, %%rsp\n\t"
        "movq %[r14v], %%r14\n\t"
        "callq *%[fn]\n\t"
        "addq $0x80, %%rsp\n\t"
        "popq %%r14\n\t"
        "movq %%rsp, %[sa]\n\t"
        : "=a"(ret), [sb] "=&r"(rsp_before), [sa] "=&r"(rsp_after)
        : [fn] "r"(entry), [r14v] "r"(r14_val)
        : "rcx", "rdx", "rsi", "rdi", "r8", "r9", "r10", "r11", "memory", "cc");
    assert(rsp_before == rsp_after);
    return ret;
}

static uint64_t call_havok_case_bc_rdi(const void *entry, uint64_t rax_val, uint64_t rdi_val)
{
    uint64_t ret = 0;
    uint64_t rsp_before = 0, rsp_after = 0;
    __asm__ volatile(
        "movq %%rsp, %[sb]\n\t"
        "movq %[raxv], %%rax\n\t"
        "movq %[rdiv], %%rdi\n\t"
        "callq *%[fn]\n\t"
        "movq %%rsp, %[sa]\n\t"
        : "=a"(ret), [sb] "=&r"(rsp_before), [sa] "=&r"(rsp_after)
        : [fn] "r"(entry), [raxv] "r"(rax_val), [rdiv] "r"(rdi_val)
        : "rcx", "rdx", "rsi", "rdi", "r8", "r9", "r10", "r11", "memory", "cc");
    assert(rsp_before == rsp_after);
    return ret;
}

static int alloc_fixed_region(uint64_t base_hint, uint64_t step, int tries,
                              size_t len, uint64_t *out_addr)
{
    for (int i = 0; i < tries; i++) {
        mach_vm_address_t addr = base_hint + (uint64_t)i * step;
        kern_return_t kr = mach_vm_allocate(mach_task_self(), &addr, len, VM_FLAGS_FIXED);
        if (kr == KERN_SUCCESS) {
            *out_addr = (uint64_t)addr;
            return 1;
        }
    }
    return 0;
}

static int alloc_havok_fixture(uint8_t **out_stub, uint64_t *out_target_page)
{
    /* Build exact verified wz144 instruction sequence at +0x69ea35e..+0x69ea380
     * and map the RIP-relative target [rip + 0x15374f49] so resuming at +0x22
     * executes the real mov rax, [rip+0x15374f49] and returns kSentinel. */
    static const uint8_t sig_vptr[8] = {
        0x49, 0x8B, 0x06,
        0x48, 0x8D, 0x4C, 0x24, 0x50
    };
    static const uint8_t sig_call[13] = {
        0xFF, 0x90, 0xB8, 0x00, 0x00, 0x00,
        0x48, 0x8B, 0x05, 0x49, 0x4F, 0x37, 0x15
    };

    for (int i = 0; i < 64; i++) {
        mach_vm_address_t stub_addr = 0x200000000ULL + (uint64_t)i * 0x100000ULL;
        if (mach_vm_allocate(mach_task_self(), &stub_addr, 0x1000, VM_FLAGS_FIXED) != KERN_SUCCESS) {
            continue;
        }
        uint64_t target_va = (uint64_t)stub_addr + 0x29ULL + 0x15374f49ULL;
        mach_vm_address_t target_page = target_va & ~0xFFFULL;
        if (mach_vm_allocate(mach_task_self(), &target_page, 0x2000, VM_FLAGS_FIXED) != KERN_SUCCESS) {
            mach_vm_deallocate(mach_task_self(), stub_addr, 0x1000);
            continue;
        }

        uint8_t *stub = (uint8_t *)(uintptr_t)stub_addr;
        memset(stub, 0x90, 0x40);
        memcpy(stub + 0x00, sig_vptr, sizeof(sig_vptr));
        memcpy(stub + 0x1C, sig_call, sizeof(sig_call));
        stub[0x29] = 0xC3; /* ret */

        *(uint64_t *)(uintptr_t)target_va = kSentinel;
        assert(mprotect(stub, 0x1000, PROT_READ | PROT_EXEC) == 0);

        *out_stub = stub;
        *out_target_page = (uint64_t)target_page;
        return 1;
    }
    return 0;
}

static vm_prot_t query_prot(uint64_t addr, vm_prot_t *out_max)
{
    mach_vm_address_t raddr = addr;
    mach_vm_size_t rsz = 0;
    vm_region_basic_info_data_64_t rinfo;
    mach_msg_type_number_t rcnt = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t robj = MACH_PORT_NULL;
    kern_return_t kr = mach_vm_region(mach_task_self(), &raddr, &rsz,
                                      VM_REGION_BASIC_INFO_64,
                                      (vm_region_info_t)&rinfo, &rcnt, &robj);
    if (robj != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), robj);
    assert(kr == KERN_SUCCESS && raddr <= addr && addr < raddr + rsz);
    if (out_max) *out_max = rinfo.max_protection;
    return rinfo.protection;
}

static int expect_fault_read(uint64_t addr)
{
    g_in_expect = 1;
    int caught = sigsetjmp(g_jb, 1);
    if (caught == 0) {
        (void)*(volatile uint64_t *)(uintptr_t)addr;
        g_in_expect = 0;
        return 0;
    }
    return caught;
}

static int expect_fault_write(uint64_t addr, uint64_t val)
{
    g_in_expect = 1;
    int caught = sigsetjmp(g_jb, 1);
    if (caught == 0) {
        *(volatile uint64_t *)(uintptr_t)addr = val;
        g_in_expect = 0;
        return 0;
    }
    return caught;
}

static int expect_fault_case_a(const void *entry, uint64_t r14_val, uint64_t *out_ret)
{
    g_in_expect = 1;
    int caught = sigsetjmp(g_jb, 1);
    if (caught == 0) {
        uint64_t r = call_havok_case_a(entry, r14_val);
        g_in_expect = 0;
        if (out_ret) *out_ret = r;
        return 0;
    }
    return caught;
}

static int expect_fault_case_bc_rdi(const void *entry, uint64_t rax_val,
                                    uint64_t rdi_val, uint64_t *out_ret)
{
    g_in_expect = 1;
    int caught = sigsetjmp(g_jb, 1);
    if (caught == 0) {
        uint64_t r = call_havok_case_bc_rdi(entry, rax_val, rdi_val);
        g_in_expect = 0;
        if (out_ret) *out_ret = r;
        return 0;
    }
    return caught;
}

static int expect_fault_case_bc(const void *entry, uint64_t rax_val, uint64_t *out_ret)
{
    return expect_fault_case_bc_rdi(entry, rax_val, 0, out_ret);
}

static int expect_fault_ud2(void)
{
    g_in_expect = 1;
    int caught = sigsetjmp(g_jb, 1);
    if (caught == 0) {
        __asm__ volatile("ud2");
        g_in_expect = 0;
        return 0;
    }
    return caught;
}

int main(int argc, char **argv)
{
    int want_havok = 1;
    int want_mempaged = 1;
    if (argc >= 3) {
        want_havok = atoi(argv[1]) != 0;
        want_mempaged = atoi(argv[2]) != 0;
    }

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_flags = SA_SIGINFO | SA_RESTART;
    sa.sa_sigaction = app_fault_handler;
    assert(sigaction(SIGSEGV, &sa, NULL) == 0);
    assert(sigaction(SIGBUS, &sa, NULL) == 0);
    assert(sigaction(SIGILL, &sa, NULL) == 0);

    /* Verify oact query returns the application's handler, never the interposer wrapper. */
    struct sigaction cur;
    memset(&cur, 0, sizeof(cur));
    assert(sigaction(SIGSEGV, NULL, &cur) == 0);
    assert((cur.sa_flags & SA_SIGINFO) && cur.sa_sigaction == app_fault_handler);
    memset(&cur, 0, sizeof(cur));
    assert(sigaction(SIGBUS, NULL, &cur) == 0);
    assert((cur.sa_flags & SA_SIGINFO) && cur.sa_sigaction == app_fault_handler);
    memset(&cur, 0, sizeof(cur));
    assert(sigaction(SIGILL, NULL, &cur) == 0);
    assert((cur.sa_flags & SA_SIGINFO) && cur.sa_sigaction == app_fault_handler);

    /* Verify HINT_NOP (0F 1F C0) still executes cleanly with zero regression. */
    __asm__ volatile(".byte 0x0f, 0x1f, 0xc0");
    assert(g_app_ill == 0);

    /* Allocate Havok 1.44.0.10435696 stub + RIP-relative target page. */
    uint8_t *stub = NULL;
    uint64_t target_page = 0;
    assert(alloc_havok_fixture(&stub, &target_page));

    /* Executable UD2 page for Case C SIGILL test. */
    uint8_t *ud2_page = mmap(NULL, 0x1000, PROT_READ | PROT_WRITE,
                             MAP_PRIVATE | MAP_ANON, -1, 0);
    assert(ud2_page != MAP_FAILED);
    ud2_page[0] = 0x0F;
    ud2_page[1] = 0x0B; /* ud2 */
    assert(mprotect(ud2_page, 0x1000, PROT_READ | PROT_EXEC) == 0);

    /* Executable stub whose first instruction performs a write to [rdi]
     * while [rsp] == stub+0x22 (+0x69ea380), simulating a valid virtual
     * method prologue hitting PAGE_GUARD / MEM_WRITE_WATCH. */
    uint8_t *write_callee_page = mmap(NULL, 0x1000, PROT_READ | PROT_WRITE,
                                      MAP_PRIVATE | MAP_ANON, -1, 0);
    assert(write_callee_page != MAP_FAILED);
    static const uint8_t write_callee_code[8] = {
        0x48, 0xC7, 0x07, 0x01, 0x00, 0x00, 0x00, /* mov qword ptr [rdi], 1 */
        0xC3                                      /* ret */
    };
    memcpy(write_callee_page, write_callee_code, sizeof(write_callee_code));
    assert(mprotect(write_callee_page, 0x1000, PROT_READ | PROT_EXEC) == 0);

    /* Low-address (<256 GB) PROT_NONE page to trigger real SIGBUS on Rosetta 2. */
    uint8_t *low_none = mmap(NULL, 0x10000, PROT_NONE,
                             MAP_PRIVATE | MAP_ANON, -1, 0);
    assert(low_none != MAP_FAILED && (uint64_t)(uintptr_t)low_none < 0x4000000000ULL);

    uint64_t ret = 0;
    int caught = 0;

    /* --- Havok Case A: fault loading vtable from unloaded hknpShape* [r14] --- */
    ret = 0;
    caught = expect_fault_case_a(stub, 0x12340000ULL, &ret);
    if (want_havok) {
        assert(caught == 0 && ret == kSentinel && g_app_segv == 0 && g_app_bus == 0);
    } else {
        assert(caught == SIGSEGV && g_app_segv == 1);
    }

    ret = 0;
    caught = expect_fault_case_a(stub, (uint64_t)(uintptr_t)low_none, &ret);
    if (want_havok) {
        assert(caught == 0 && ret == kSentinel && g_app_bus == 0);
    } else {
        assert(caught == SIGBUS);
    }

    /* --- Havok Case B: canonical unmapped, non-canonical, and PROT_NONE [rax+0xb8] --- */
    ret = 0;
    caught = expect_fault_case_bc(stub + 0x1C, 0x12340000ULL, &ret);
    if (want_havok) {
        assert(caught == 0 && ret == kSentinel);
    } else {
        assert(caught == SIGSEGV);
    }

    ret = 0;
    caught = expect_fault_case_bc(stub + 0x1C, 0x06AE06B006AF06AEULL, &ret);
    if (want_havok) {
        assert(caught == 0 && ret == kSentinel);
    } else {
        assert(caught == SIGSEGV || caught == SIGBUS);
    }

    ret = 0;
    caught = expect_fault_case_bc(stub + 0x1C, (uint64_t)(uintptr_t)low_none, &ret);
    if (want_havok) {
        assert(caught == 0 && ret == kSentinel);
    } else {
        assert(caught == SIGBUS);
    }

    /* --- Havok Case C: indirect call [rax+0xb8] jumped to bogus target --- */
    uint64_t fake_vt[32];
    memset(fake_vt, 0, sizeof(fake_vt));

    /* C1: unmapped canonical call target (SIGSEGV) */
    fake_vt[0xB8 / 8] = 0x12340000ULL;
    ret = 0;
    caught = expect_fault_case_bc(stub + 0x1C, (uint64_t)(uintptr_t)fake_vt, &ret);
    if (want_havok) {
        assert(caught == 0 && ret == kSentinel);
    } else {
        assert(caught == SIGSEGV);
    }

    /* C2: PROT_NONE mapped call target (SIGBUS) */
    fake_vt[0xB8 / 8] = (uint64_t)(uintptr_t)low_none;
    ret = 0;
    caught = expect_fault_case_bc(stub + 0x1C, (uint64_t)(uintptr_t)fake_vt, &ret);
    if (want_havok) {
        assert(caught == 0 && ret == kSentinel);
    } else {
        assert(caught == SIGBUS || caught == SIGSEGV);
    }

    /* C3: executable UD2 target (SIGILL) */
    fake_vt[0xB8 / 8] = (uint64_t)(uintptr_t)ud2_page;
    ret = 0;
    caught = expect_fault_case_bc(stub + 0x1C, (uint64_t)(uintptr_t)fake_vt, &ret);
    if (want_havok) {
        assert(caught == 0 && ret == kSentinel && g_app_ill == 0);
    } else {
        assert(caught == SIGILL);
    }

    /* C4 (negative): write page fault inside valid virtual callee with [rsp]==+0x69ea380
     * MUST NEVER be swallowed by Case C (protects PAGE_GUARD / MEM_WRITE_WATCH). */
    fake_vt[0xB8 / 8] = (uint64_t)(uintptr_t)write_callee_page;
    int pre_c4_bus = g_app_bus;
    caught = expect_fault_case_bc_rdi(stub + 0x1C, (uint64_t)(uintptr_t)fake_vt,
                                      (uint64_t)(uintptr_t)low_none, &ret);
    assert(caught == SIGBUS && g_app_bus == pre_c4_bus + 1);

    int pre_c4_segv = g_app_segv;
    caught = expect_fault_case_bc_rdi(stub + 0x1C, (uint64_t)(uintptr_t)fake_vt,
                                      0x12340000ULL, &ret);
    assert(caught == SIGSEGV && g_app_segv == pre_c4_segv + 1);

    /* --- Mem_Paged concurrent write guard (high-address >=256 GB PROT_NONE, max RWX) --- */
    uint64_t mp_addr = 0;
    assert(alloc_fixed_region(0x7000000000ULL, 0x10000000ULL, 32, 0x20000, &mp_addr));
    assert(mach_vm_protect(mach_task_self(), mp_addr, 0x20000, TRUE,
                           VM_PROT_READ | VM_PROT_WRITE | VM_PROT_EXECUTE) == KERN_SUCCESS);
    assert(mach_vm_protect(mach_task_self(), mp_addr, 0x20000, FALSE, VM_PROT_NONE) == KERN_SUCCESS);
    vm_prot_t mp_max = 0;
    assert(query_prot(mp_addr, &mp_max) == VM_PROT_NONE);
    assert(mp_max == (VM_PROT_READ | VM_PROT_WRITE | VM_PROT_EXECUTE));

    /* Negative: READ fault on Mem_Paged PROT_NONE must NEVER be swallowed. */
    int pre_faults = g_app_segv + g_app_bus;
    caught = expect_fault_read(mp_addr + 0x1000);
    assert((caught == SIGBUS || caught == SIGSEGV) && (g_app_segv + g_app_bus) == pre_faults + 1);
    assert(query_prot(mp_addr + 0x1000, NULL) == VM_PROT_NONE);

    /* Positive/Gated: WRITE fault on Mem_Paged PROT_NONE. */
    pre_faults = g_app_segv + g_app_bus;
    caught = expect_fault_write(mp_addr + 0x1238, kMemPagedVal);
    if (want_mempaged) {
        assert(caught == 0 && (g_app_segv + g_app_bus) == pre_faults);
        assert(*(volatile uint64_t *)(uintptr_t)(mp_addr + 0x1238) == kMemPagedVal);
        assert(query_prot(mp_addr + 0x1238, NULL) == (VM_PROT_READ | VM_PROT_WRITE));
    } else {
        assert((caught == SIGBUS || caught == SIGSEGV) && (g_app_segv + g_app_bus) == pre_faults + 1);
        assert(query_prot(mp_addr + 0x1238, NULL) == VM_PROT_NONE);
    }

    /* Large (>16 MB) Mem_Paged region caps recommit window to 4 MB around fault. */
    if (want_mempaged) {
        uint64_t big_addr = 0;
        assert(alloc_fixed_region(0x7200000000ULL, 0x10000000ULL, 32, 0x1400000, &big_addr));
        assert(mach_vm_protect(mach_task_self(), big_addr, 0x1400000, TRUE,
                               VM_PROT_READ | VM_PROT_WRITE | VM_PROT_EXECUTE) == KERN_SUCCESS);
        assert(mach_vm_protect(mach_task_self(), big_addr, 0x1400000, FALSE, VM_PROT_NONE) == KERN_SUCCESS);
        pre_faults = g_app_segv + g_app_bus;
        caught = expect_fault_write(big_addr + 0x800100, kMemPagedVal);
        assert(caught == 0 && (g_app_segv + g_app_bus) == pre_faults);
        assert(*(volatile uint64_t *)(uintptr_t)(big_addr + 0x800100) == kMemPagedVal);
        assert(query_prot(big_addr + 0x800100, NULL) == (VM_PROT_READ | VM_PROT_WRITE));
        assert(query_prot(big_addr, NULL) == VM_PROT_NONE);
        mach_vm_deallocate(mach_task_self(), big_addr, 0x1400000);
    }

    /* --- Negative chaining tests: unrelated faults always reach the app handler --- */
    int prev_segv = g_app_segv;
    assert(expect_fault_read(0x12340000ULL) == SIGSEGV);
    assert(g_app_segv == prev_segv + 1);

    int prev_bus = g_app_bus;
    assert(expect_fault_write((uint64_t)(uintptr_t)low_none + 0x100, 1) == SIGBUS);
    assert(g_app_bus == prev_bus + 1);

    int prev_ill = g_app_ill;
    assert(expect_fault_ud2() == SIGILL);
    assert(g_app_ill == prev_ill + 1);

    mach_vm_deallocate(mach_task_self(), mp_addr, 0x20000);
    mach_vm_deallocate(mach_task_self(), (mach_vm_address_t)(uintptr_t)stub, 0x1000);
    mach_vm_deallocate(mach_task_self(), target_page, 0x2000);
    munmap(ud2_page, 0x1000);
    munmap(write_callee_page, 0x1000);
    munmap(low_none, 0x10000);

    printf("PASS wz144 live Rosetta 2 guards (havok=%d mempaged=%d)\n", want_havok, want_mempaged);
    return 0;
}
