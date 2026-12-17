/* Rosetta compatibility for the 1.67 offline build only. The 32/64/16-bit
 * forms of NOP r/m (0F 1F /0) with mod=3 can fault on every execution.
 * The same instruction with ModRM=00 is also an architectural NOP, performs
 * no memory access and translates normally. Only canonicalize repeatedly
 * faulting NOPs in a private copy of the known executable mapping.
 *
 * The signal path only counts candidates using lock-free atomics. All VM
 * work runs on a helper thread. Unrecognized builds, cold sites and errors
 * keep using the original single-instruction SIGILL fallback. */
#include <stdatomic.h>
#include <libkern/OSCacheControl.h>

_Static_assert(ATOMIC_LLONG_LOCK_FREE == 2 && ATOMIC_INT_LOCK_FREE == 2,
               "Signal counters must be lock-free");

#define MW19_IMAGE_BASE UINT64_C(0x140000000)
#define MW19_TEXT_RVA 0x1000u
#define MW19_TEXT_SIZE 0x071d4200u
#define MW19_NOP_SLOTS 2048u
#define MW19_NOP_THRESHOLD 6u

struct nop_site {
    _Atomic uint64_t key;
    _Atomic unsigned hits;
};
static struct nop_site nop_sites[MW19_NOP_SLOTS];
static _Atomic unsigned nop_enabled;

static uint32_t nop_form(const uint8_t *p, int len)
{
    if (len != 3 && len != 4) return 0;
    uint32_t prefix = 0;
    if (len == 4) {
        if (*p != 0x48 && *p != 0x66) return 0;
        prefix = *p++;
    }
    if (p[0] != 0x0f || p[1] != 0x1f || (p[2] & 0xf8) != 0xc0) return 0;
    return (prefix << 24) | 0x000f1f00u | p[2];
}

static void count_nop(uint64_t pc, int len)
{
    if (!atomic_load_explicit(&nop_enabled, memory_order_relaxed)) return;
    if (pc < MW19_IMAGE_BASE + MW19_TEXT_RVA ||
        pc + len > MW19_IMAGE_BASE + MW19_TEXT_RVA + MW19_TEXT_SIZE) return;
    uint32_t form = nop_form((const uint8_t *)(uintptr_t)pc, len);
    if (!form) return;

    uint64_t key = ((uint64_t)form << 32) | (pc - MW19_IMAGE_BASE);
    unsigned first = ((uint32_t)pc * 2654435761u) >> 21;
    for (unsigned j = 0; j < 4; ++j) {
        struct nop_site *site = &nop_sites[(first+j) & (MW19_NOP_SLOTS-1)];
        uint64_t old = atomic_load_explicit(&site->key, memory_order_relaxed);
        if (!old && atomic_compare_exchange_strong_explicit(&site->key, &old, key,
                  memory_order_relaxed, memory_order_relaxed)) old = key;
        if (old != key) continue;
        atomic_fetch_add_explicit(&site->hits, 1, memory_order_release);
        break;
    }
}

static int known_offline_image(void)
{
    /* Check the PE32+ header and first section of the measured build.
     * Reject rebased or changed images instead of searching process memory. */
    uint8_t h[760];
    if (!safe_read(MW19_IMAGE_BASE, h, sizeof(h))) return 0;
    uint32_t pe, stamp, size, rva, image_size, header_size, flags;
    uint64_t base;
    memcpy(&pe, h + 60, 4);
    if (memcmp(h, "MZ", 2) || pe != 456 || memcmp(h+pe, "PE\0\0\x64\x86\x09\x00", 8) ||
        h[pe+20] != 240 || h[pe+21] != 0 || h[pe+24] != 11 || h[pe+25] != 2) return 0;
    memcpy(&stamp, h + pe + 8, 4);
    memcpy(&base, h + pe + 48, 8);
    memcpy(&image_size, h + pe + 80, 4);
    memcpy(&header_size, h + pe + 84, 4);
    const uint8_t *section = h + pe + 24 + 240;
    memcpy(&size, section + 8, 4);
    memcpy(&rva, section + 12, 4);
    memcpy(&flags, section + 36, 4);
    return stamp == 0x664269fbu && base == MW19_IMAGE_BASE &&
           image_size == 0x218ffc00u && header_size == 0x600 && flags == 0x60000020u &&
           !memcmp(section, ".text\0\0", 8) && size == MW19_TEXT_SIZE && rva == MW19_TEXT_RVA;
}

static int private_page(mach_vm_address_t page, vm_region_basic_info_data_64_t *info)
{
    mach_vm_address_t start = page;
    mach_vm_size_t size = 0;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t object = MACH_PORT_NULL;
    kern_return_t kr = mach_vm_region(mach_task_self(), &start, &size, VM_REGION_BASIC_INFO_64,
                                      (vm_region_info_t)info, &count, &object);
    if (object) mach_port_deallocate(mach_task_self(), object);
    return kr == KERN_SUCCESS && start <= page && start + size >= page + vm_page_size && !info->shared;
}

static int restore_nop_page(mach_vm_address_t page, vm_prot_t protection)
{
    for (unsigned i = 0; i < 3; ++i) {
        if (mach_vm_protect(mach_task_self(), page, vm_page_size, FALSE, protection) == KERN_SUCCESS)
            return 1;
        vm_region_basic_info_data_64_t current;
        if (!private_page(page, &current)) break;
        if (current.protection == protection) return 1;
        if (current.protection != (protection | VM_PROT_WRITE)) break;
    }
    return 0;
}

static int normalize_nop(uint64_t key)
{
    const uint32_t form = key >> 32;
    const int len = (form >> 24) ? 4 : 3;
    const uint64_t pc = MW19_IMAGE_BASE + (uint32_t)key;
    if (!form || pc < MW19_IMAGE_BASE + MW19_TEXT_RVA ||
        pc + len > MW19_IMAGE_BASE + MW19_TEXT_RVA + MW19_TEXT_SIZE) return 0;
    const mach_vm_size_t page_size = vm_page_size;
    const mach_vm_address_t page = pc & ~(page_size-1);
    if (pc + len > page + page_size) return 0;
    vm_region_basic_info_data_64_t info;
    if (!private_page(page, &info) ||
        info.protection != (VM_PROT_READ | VM_PROT_EXECUTE) || !(info.max_protection & VM_PROT_WRITE))
        return 0;
    uint8_t bytes[4];
    if (!safe_read(pc, bytes, len) || nop_form(bytes, len) != form) return 0;

    /* Keep the page executable for other threads. The only byte that can
     * change is the validated register ModRM of this NOP, atomically. */
    if (mach_vm_protect(mach_task_self(), page, page_size, FALSE,
                        info.protection | VM_PROT_COPY | VM_PROT_WRITE) != KERN_SUCCESS) return 0;
    uint8_t expected = (uint8_t)form;
    int changed = safe_read(pc, bytes, len) && nop_form(bytes, len) == form &&
        __atomic_compare_exchange_n((uint8_t *)(uintptr_t)(pc+len-1), &expected, 0, 0,
                                    __ATOMIC_SEQ_CST, __ATOMIC_RELAXED);
    if (changed) sys_icache_invalidate((void *)(uintptr_t)pc, len);
    if (!restore_nop_page(page, info.protection)) return -1;
    return changed;
}

static void *nop_worker(void *unused)
{
    (void)unused;
    unsigned char tried[MW19_NOP_SLOTS] = {0};
    int verified = 0;
    unsigned attempts = 0, normalized = 0;
    while (attempts < 256) {
        usleep(250000);
        unsigned before = normalized;
        for (unsigned i = 0; i < MW19_NOP_SLOTS && attempts < 256; ++i) {
            struct nop_site *site = &nop_sites[i];
            if (tried[i] || !atomic_load_explicit(&site->hits, memory_order_relaxed)) continue;
            unsigned hits = atomic_exchange_explicit(&site->hits, 0, memory_order_acquire);
            if (hits < MW19_NOP_THRESHOLD) continue;
            if (!verified && !(verified = known_offline_image())) {
                fprintf(stderr, "[mw19-nop] different executable, using signal fallback\n");
                goto stop;
            }
            ++attempts;
            tried[i] = 1;
            int result = normalize_nop(atomic_load_explicit(&site->key, memory_order_relaxed));
            if (result < 0) {
                fprintf(stderr, "[mw19-nop] could not restore page protection, stopping\n");
                goto stop;
            }
            normalized += result;
        }
        if (normalized > before)
            fprintf(stderr, "[mw19-nop] normalized %u hot NOPs (%u total)\n", normalized-before, normalized);
    }
stop:
    atomic_store(&nop_enabled, 0);
    return NULL;
}

static void start_nop_worker(void)
{
    const char *mode = getenv("MW19_HOT_NOP");
    if (!mode || strcmp(mode, "1")) return;
    pthread_t thread;
    if (!pthread_create(&thread, NULL, nop_worker, NULL)) {
        pthread_detach(thread);
        atomic_store(&nop_enabled, 1);
    }
}
