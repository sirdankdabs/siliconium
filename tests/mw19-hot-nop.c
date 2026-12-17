/* Isolated tests for the Rosetta NOP eligibility and accounting rules.
 * The only mapped fixture is non-executable data. No signals are sent. */
#include <assert.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#ifndef __x86_64__
#error Run the x86_64 fixture through tests/mw19-hot-nop.sh
#endif

static uint8_t image[760];
static unsigned reads, ticks, queries;
static int readable = 1;
static void *(*worker)(void *);

static int safe_read(uint64_t address, void *out, size_t size)
{
    assert(address == 0x140000000ULL && size == sizeof(image));
    ++reads;
    if (!readable) return 0;
    memcpy(out, image, size);
    return 1;
}

/* Capture the worker instead of starting a thread. Deny all VM requests,
 * including a hard failure if anything tries to change page permissions. */
static int capture(pthread_t *t, const pthread_attr_t *attr,
                   void *(*entry)(void *), void *arg)
{
    assert(!attr && !arg && !worker);
    *t = pthread_self();
    worker = entry;
    return 0;
}

static kern_return_t deny_region(mach_port_t task, ...)
{
    (void)task;
    ++queries;
    return KERN_FAILURE;
}

#define pthread_create capture
#define pthread_detach(t) ((void)(t))
#define usleep(delay) assert(++ticks <= 2)
#define mach_vm_region deny_region
#define mach_vm_protect(...) (abort(), KERN_FAILURE)
#include "../kit/tools/mw19-hot-nop.h"

static void check_forms(void)
{
    uint8_t data[] = {0, 0x0f, 0x1f, 0, 0};
    for (unsigned m = 0; m < 256; ++m) {
        data[3] = m;
        uint32_t plain = m >= 0xc0 && m <= 0xc7 ? 0x000f1f00u | m : 0;
        assert(nop_form(data + 1, 3) == plain);
        for (unsigned prefix = 0; prefix < 256; ++prefix) {
            data[0] = prefix;
            uint32_t want = plain && (prefix == 0x48 || prefix == 0x66)
                ? (prefix << 24) | plain : 0;
            assert(nop_form(data, 4) == want);
        }
    }
    const uint8_t wrong[][4] = {{0x0f,0x18,0xc0}, {0x0f,0x0d,0xc0},
                                {0x0e,0x1f,0xc0}, {0x48,0x0f,0x1e,0xc0}};
    for (unsigned i = 0; i < 4; ++i) assert(!nop_form(wrong[i], i == 3 ? 4 : 3));
    const uint8_t valid[] = {0x48, 0x0f, 0x1f, 0xc0, 0};
    for (int n = -1; n <= 5; ++n)
        if (n != 4) assert(!nop_form(valid, n));
    puts("PASS exact unprefixed, 48 and 66 NOP forms and rejection cases");
}

static void check_image(void)
{
    /* Independent little-endian PE32+ header fixture, no instructions. */
    memcpy(image, "MZ", 2);
    memcpy(image + 60, "\xc8\x01", 2);
    memcpy(image + 456, "PE\0\0\x64\x86", 6);
    image[462] = 9;
    memcpy(image + 464, "\xfb\x69\x42\x66", 4);
    image[476] = 240;
    memcpy(image + 480, "\x0b\x02", 2);
    memcpy(image + 504, "\0\0\0\x40\x01", 5);
    memcpy(image + 536, "\x00\xfc\x8f\x21", 4);
    image[541] = 6;
    memcpy(image + 720, ".text", 5);
    memcpy(image + 728, "\0\x42\x1d\x07", 4);
    image[733] = 0x10;
    memcpy(image + 756, "\x20\x00\x00\x60", 4);
    assert(known_offline_image());
    const unsigned offsets[] = {0, 60, 63, 456, 460, 464, 476, 477, 480, 481,
                                462, 463, 504, 508, 536, 541, 720, 727, 728, 732, 756, 759};
    for (unsigned i = 0; i < sizeof(offsets) / sizeof(*offsets); ++i) {
        image[offsets[i]] ^= 0x80;
        assert(!known_offline_image());
        image[offsets[i]] ^= 0x80;
    }
    readable = 0;
    assert(!known_offline_image());
    readable = 1;
    puts("PASS PE version, machine, image base, section bounds and unreadable header");
}

static void clear_sites(void)
{
    for (unsigned i = 0; i < MW19_NOP_SLOTS; ++i) {
        atomic_store(&nop_sites[i].key, 0);
        atomic_store(&nop_sites[i].hits, 0);
    }
}

static void check_counters(void)
{
    const uint64_t begin = MW19_IMAGE_BASE + MW19_TEXT_RVA;
    const uint64_t end = begin + MW19_TEXT_SIZE;
    /* Address hint only. Never replace existing mappings. */
    uint8_t *p = mmap((void *)(uintptr_t)begin, vm_page_size, PROT_READ | PROT_WRITE,
                      MAP_PRIVATE | MAP_ANON, -1, 0);
    uint64_t pc = (uintptr_t)p;
    assert(p != MAP_FAILED && pc >= begin && pc + 4 <= end);
    memcpy(p, "\x48\x0f\x1f\xc3", 4);
    assert(!atomic_load(&nop_enabled));
    assert(!unsetenv("MW19_HOT_NOP"));
    start_nop_worker();
    assert(!worker && !atomic_load(&nop_enabled));
    assert(!setenv("MW19_HOT_NOP", "0", 1));
    start_nop_worker();
    assert(!worker && !atomic_load(&nop_enabled));
    count_nop(pc, 4);
    assert(!setenv("MW19_HOT_NOP", "1", 1));
    start_nop_worker();
    assert(worker && atomic_load(&nop_enabled));
    count_nop(begin - 1, 4);
    count_nop(end - 3, 4);
    count_nop(pc, 3);
    for (unsigned i = 0; i < MW19_NOP_SLOTS; ++i)
        assert(!atomic_load(&nop_sites[i].key) && !atomic_load(&nop_sites[i].hits));

    unsigned first = ((uint32_t)pc * 2654435761u) >> 21;
    for (unsigned j = 0; j < 4; ++j)
        atomic_store(&nop_sites[(first + j) % MW19_NOP_SLOTS].key, j + 1);
    count_nop(pc, 4);
    for (unsigned i = 0; i < MW19_NOP_SLOTS; ++i)
        assert(!atomic_load(&nop_sites[i].hits));
    struct nop_site *last = &nop_sites[(first + 3) % MW19_NOP_SLOTS];
    atomic_store(&last->key, 0);
    for (unsigned j = 0; j < MW19_NOP_THRESHOLD; ++j) count_nop(pc, 4);
    assert(atomic_load(&last->key) == (0x480f1fc300000000ULL | (pc - MW19_IMAGE_BASE)));
    assert(atomic_load(&last->hits) == MW19_NOP_THRESHOLD);
    assert(!munmap(p, vm_page_size));
    puts("PASS opt-out, address bounds, four-probe limit and repeated hit accounting");

    reads = 0;
    image[464] ^= 1;
    worker(NULL);
    assert(reads == 1 && !queries && !atomic_load(&nop_enabled));
    image[464] ^= 1;
    puts("PASS changed image disables worker before any VM query");
}

static void check_budget(void)
{
    clear_sites();
    reads = ticks = 0;
    atomic_store(&nop_enabled, 1);
    for (unsigned i = 0; i < 258; ++i) {
        atomic_store(&nop_sites[i].key, 0x000f1fc000000000ULL | (MW19_TEXT_RVA + 4 * i));
        atomic_store(&nop_sites[i].hits, MW19_NOP_THRESHOLD - (i == 0));
    }
    worker(NULL);
    assert(reads == 1 && ticks == 1 && queries == 256 && !atomic_load(&nop_enabled));
    assert(!atomic_load(&nop_sites[256].hits));
    assert(atomic_load(&nop_sites[257].hits) == MW19_NOP_THRESHOLD);
    puts("PASS cold sites skipped and worker stops after 256 denied queries");
}

int main(void)
{
    check_forms();
    check_image();
    check_counters();
    check_budget();
    return 0;
}
