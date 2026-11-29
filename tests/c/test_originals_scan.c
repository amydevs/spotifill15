// Native test of src/originals_scan.h (libspotifill's per-image table scan).
//
// Each fake image is placed so it ends exactly at an unreadable guard page:
// any read past the image's header/__TEXT crashes this program, like the
// shared-cache libraries crashed Spotify at launch before the fix.

#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#include "../../src/originals_scan.h"

static long page;

// `size` bytes of zeroed memory followed by a PROT_NONE page.
static uint8_t *guarded(size_t size) {
    size_t span = (size + page - 1) / page * page;
    uint8_t *m = mmap(NULL, span + page, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    assert(m != MAP_FAILED);
    assert(mprotect(m + span, page, PROT_NONE) == 0);
    return m + span - size;
}

// Header + one __TEXT segment with one section at `sectOffset`.
static uint8_t *image(size_t size, uint32_t flags, uint64_t vmsize, uint32_t sectOffset) {
    uint8_t *m = guarded(size);
    memset(m, 0, size);
    SFMachHeader64 *mh = (void *)m;
    SFSegmentCommand64 *seg = (void *)(mh + 1);
    SFSection64 *sect = (void *)(seg + 1);
    *mh = (SFMachHeader64){kSFMHMagic64, 0x0100000C, 0, 2, 1, sizeof *seg + sizeof *sect, flags, 0};
    *seg = (SFSegmentCommand64){kSFLCSegment64, sizeof *seg + sizeof *sect, "__TEXT", 0x100000000, vmsize, 0,
                                vmsize, 5, 5, 1, 0};
    *sect = (SFSection64){"__text", "__TEXT", 0x100000000 + sectOffset, 4, sectOffset, 2, 0, 0, 0, 0, 0, 0};
    return m;
}

static int failures;
#define CHECK(cond)                                                     \
    do {                                                                \
        if (!(cond)) {                                                  \
            fprintf(stderr, "%s:%d: CHECK failed: %s\n", __FILE__, __LINE__, #cond); \
            failures++;                                                 \
        }                                                               \
    } while (0)

int main(void) {
    page = sysconf(_SC_PAGESIZE);
    uint64_t start = 0, size = 0;

    // Patched image: table found, __TEXT range reported with the slide applied.
    uint8_t *m = image(0x2000, 0, 0x2000, 0x1000);
    memcpy(m + 0x800, "SPFLXJ01", 8);
    CHECK(spotifill_find_originals(m, 0x4000, &start, &size) == m + 0x800);
    CHECK(start == 0x100004000 && size == 0x2000);

    // Unpatched image: scans the padding up to the first section, finds nothing.
    m = image(0x2000, 0, 0x2000, 0x1000);
    CHECK(spotifill_find_originals(m, 0, &start, &size) == NULL);

    // The launch crash: a shared-cache library, whose section offsets are
    // relative to the whole cache (far beyond the image). Must not be scanned.
    m = image(page, kSFMHDylibInCache, 0x200000, 0x10000000);
    CHECK(spotifill_find_originals(m, 0, &start, &size) == NULL);

    // Not flagged as cached but sections claim to lie past __TEXT: don't follow.
    m = image(page, 0, page, 0x10000000);
    CHECK(spotifill_find_originals(m, 0, &start, &size) == NULL);

    // Load commands claiming more than sizeofcmds: stop instead of walking off.
    m = image(page, 0, page, 0x800);
    ((SFMachHeader64 *)m)->ncmds = 1000;
    CHECK(spotifill_find_originals(m, 0, &start, &size) == NULL);
    m = image(page, 0, page, 0x800);
    ((SFSegmentCommand64 *)(m + sizeof(SFMachHeader64)))->cmdsize = 0;
    CHECK(spotifill_find_originals(m, 0, &start, &size) == NULL);

    // 32-bit / non-Mach-O headers are ignored.
    m = guarded(64);
    memset(m, 0, 64);
    *(uint32_t *)m = 0xFEEDFACE;
    CHECK(spotifill_find_originals(m, 0, &start, &size) == NULL);

    if (failures) return 1;
    puts("originals_scan: all checks passed");
    return 0;
}
