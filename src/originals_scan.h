// Finding the patcher's saved-originals table ("SPFLXJ01", see
// tools/spotifill.py write_originals_blob) in a loaded image's header padding.
//
// Self-contained (its own Mach-O struct layouts, no Apple headers) so the
// test suite can compile and run it natively: tests/c/test_originals_scan.c.
// It runs for every image dyld loads, system libraries included, so it must
// never read outside the image's header and __TEXT segment.

#ifndef SPOTIFILL_ORIGINALS_SCAN_H
#define SPOTIFILL_ORIGINALS_SCAN_H

#include <stdint.h>
#include <string.h>

enum {
    kSFMHMagic64 = 0xFEEDFACF,
    kSFMHDylibInCache = 0x80000000u,  // MH_DYLIB_IN_CACHE
    kSFLCSegment64 = 0x19,
};

typedef struct { uint32_t magic, cputype, cpusubtype, filetype, ncmds, sizeofcmds, flags, reserved; } SFMachHeader64;
typedef struct { uint32_t cmd, cmdsize; } SFLoadCommand;
typedef struct {
    uint32_t cmd, cmdsize;
    char segname[16];
    uint64_t vmaddr, vmsize, fileoff, filesize;
    int32_t maxprot, initprot;
    uint32_t nsects, flags;
} SFSegmentCommand64;
typedef struct {
    char sectname[16], segname[16];
    uint64_t addr, size;
    uint32_t offset, align, reloff, nreloc, flags, reserved1, reserved2, reserved3;
} SFSection64;

// Returns the table, or NULL if the image has none; on success also returns
// the image's __TEXT range (slid) for address lookups.
static inline const uint8_t *spotifill_find_originals(const void *header, intptr_t slide,
                                                      uint64_t *textStart, uint64_t *textSize) {
    const SFMachHeader64 *mh = header;
    // Only patched images carry a table. Libraries in the dyld shared cache never
    // do, and their section file offsets are relative to the cache, not the image.
    if (mh->magic != kSFMHMagic64 || (mh->flags & kSFMHDylibInCache)) return NULL;
    const uint8_t *base = header;
    uint64_t firstSection = 0, start = 0, size = 0;
    const uint8_t *lc = base + sizeof *mh;
    const uint8_t *lcEnd = lc + mh->sizeofcmds;
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const SFLoadCommand *cmd = (const void *)lc;
        if (lc + sizeof *cmd > lcEnd || cmd->cmdsize < sizeof *cmd || lc + cmd->cmdsize > lcEnd) return NULL;
        if (cmd->cmd == kSFLCSegment64 && cmd->cmdsize >= sizeof(SFSegmentCommand64)) {
            const SFSegmentCommand64 *seg = (const void *)lc;
            if (strncmp(seg->segname, "__TEXT", sizeof seg->segname) == 0) {
                start = seg->vmaddr + (uint64_t)slide;
                size = seg->vmsize;
            }
            const SFSection64 *sect = (const void *)(seg + 1);
            uint32_t nsects = (cmd->cmdsize - sizeof *seg) / sizeof *sect;
            if (seg->nsects < nsects) nsects = seg->nsects;
            for (uint32_t k = 0; k < nsects; k++)
                if (sect[k].offset && (!firstSection || sect[k].offset < firstSection)) firstSection = sect[k].offset;
        }
        lc += cmd->cmdsize;
    }
    // The table sits in the header padding, before the first section and always
    // inside the (mapped) __TEXT segment.
    if (!firstSection || !size || firstSection > size) return NULL;
    for (uint64_t o = (sizeof *mh + mh->sizeofcmds + 7) & ~7ull; o + 16 <= firstSection; o += 8) {
        if (memcmp(base + o, "SPFLXJ01", 8) == 0) {
            *textStart = start;
            *textSize = size;
            return base + o;
        }
    }
    return NULL;
}

#endif
