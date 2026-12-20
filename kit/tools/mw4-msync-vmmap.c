/*
 * Siliconium: Wine 12 ARM64 wineserver msync mach_vm_map recovery interposer
 * for Call of Duty: Modern Warfare 4 (2026).
 *
 * In the pinned ARM64 wineserver build, msync's _get_shm() calls
 * mach_vm_map(..., &addr, ..., VM_FLAGS_ANYWHERE, ...) with an uninitialized
 * stack local for `addr`. When prior stack traffic (such as HID/XInput/power
 * service names in winebus) leaves a non-zero high address in that slot,
 * macOS 27 returns KERN_NO_SPACE (3) and wineserver exits immediately,
 * stranding sp26-cod.exe indefinitely before Direct3D 12 initializes.
 *
 * Scoped strictly to MW4's wineserver via DYLD_INSERT_LIBRARIES. Never loaded
 * into wine, CrossArchitecture, D3DMetal, or the game process. Modifies no
 * binaries on disk and never alters fixed-address mappings.
 */

#include <mach/mach_vm.h>
#include <pthread.h>
#include <pthread/qos.h>
#include <stdio.h>
#include <stdlib.h>

#define DYLD_INTERPOSE(_replacement, _replacee) \
    __attribute__((used)) static struct { \
        const void *replacement; \
        const void *replacee; \
    } _interpose_##_replacee __attribute__((section("__DATA,__interpose"))) = { \
        (const void *)(unsigned long)&_replacement, \
        (const void *)(unsigned long)&_replacee \
    };

static kern_return_t safe_mach_vm_map(
    vm_map_t target_task,
    mach_vm_address_t *address,
    mach_vm_size_t size,
    mach_vm_offset_t mask,
    int flags,
    mem_entry_name_port_t object,
    memory_object_offset_t offset,
    boolean_t copy,
    vm_prot_t cur_protection,
    vm_prot_t max_protection,
    vm_inherit_t inheritance)
{
    kern_return_t kr = mach_vm_map(target_task, address, size, mask, flags,
                                   object, offset, copy,
                                   cur_protection, max_protection, inheritance);
    if ((kr == KERN_NO_SPACE || kr == KERN_INVALID_ADDRESS) &&
        (flags & VM_FLAGS_ANYWHERE) && address != NULL && *address != 0) {
        mach_vm_address_t bad = *address;
        *address = 0;
        kr = mach_vm_map(target_task, address, size, mask, flags,
                         object, offset, copy,
                         cur_protection, max_protection, inheritance);
        if (kr == KERN_SUCCESS) {
            const char *log_env = getenv("MW4_MSYNC_LOG");
            if (log_env && log_env[0] == '1' && log_env[1] == '\0') {
                fprintf(stderr,
                        "msync: recovered mach_vm_map KERN_NO_SPACE (hint 0x%llx -> 0x%llx)\n",
                        (unsigned long long)bad, (unsigned long long)*address);
            }
        }
    }
    return kr;
}

DYLD_INTERPOSE(safe_mach_vm_map, mach_vm_map)

__attribute__((constructor))
static void mw4_msync_elevate_qos(void)
{
    /* Elevate wineserver's single-threaded IPC event loop onto Apple Silicon
     * Performance cores unprivileged (reduces wake/IPC jitter under load).
     * Opt-out via SIL_WINESERVER_QOS=0 or MW4_WINESERVER_QOS=0. */
    const char *sil_env = getenv("SIL_WINESERVER_QOS");
    if (sil_env && sil_env[0] == '0' && sil_env[1] == '\0')
        return;
    const char *mw4_env = getenv("MW4_WINESERVER_QOS");
    if (mw4_env && mw4_env[0] == '0' && mw4_env[1] == '\0')
        return;
    (void)pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
}
