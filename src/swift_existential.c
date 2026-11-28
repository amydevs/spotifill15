// Swift 5.7 extended existentials (`any P<T>`, `any ~Copyable`, ...) on the
// iOS 15 (Swift 5.5) runtime, which has neither the metadata kind nor the
// entry points.
//
// Layout: `any P<T>` has the same layout, value witnesses and witness-table
// order as the plain existential `any P`, so we build that metadata with the
// old runtime. To keep casts *to* constrained existentials correct, every
// (shape, generalization args) pair gets its own copy of the plain metadata,
// remembered in a side table; swift_dynamicCast (overridden below) checks the
// shape's same-type requirements (`T_i == Self.Assoc`) against the value's
// dynamic type before letting the old runtime do the protocol cast. Without
// that, `x as? any ReactiveValue<Any>` would succeed for a ReactiveValue<String>
// and Spotify would read a String as an Any.
//
// Entry points:
//  - swift_getExtendedExistentialTypeMetadata(shape, args): called by compiled code.
//  - swift_getTypeByMangledNameInContext[InMetadataState]: overridden to resolve
//    names of the form `<shape-ref> <args> Xj [Sg]` (the patcher leaves exactly
//    these unrewritten); everything else goes to the real runtime.
//  - swift_dynamicCast: overridden as described above.
//
// Shape layout (swift/ABI/Metadata.h, TargetNonUniqueExtendedExistentialTypeShape):
//   int32  UniqueCache (relative)          <- only in the non-unique form
//   uint32 Flags
//   int32  ExistentialType (relative mangled name)
//   GenericContextDescriptorHeader ReqSigHeader  {u16 params, reqs, keyargs, flags}
//   trailing: [TypeExpression i32] [SuggestedValueWitnesses i32] [GenSigHeader 8B]
//             [GenericParamDescriptor u8 x (implicit ? 0 : n), padded to 4]
//             GenericRequirementDescriptor x ReqSig.reqs, then x GenSig.reqs

#include <dlfcn.h>
#include <os/lock.h>
#include <os/log.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define EXPORT __attribute__((visibility("default")))

enum {
    kSpecialKindMask = 0xFF,
    kSpecialNone = 0, kSpecialClass = 1, kSpecialMetatype = 2, kSpecialExplicitLayout = 3,
    kHasGeneralizationSignature = 0x100,
    kHasTypeExpression = 0x200,
    kHasSuggestedValueWitnesses = 0x400,
    kHasImplicitReqSigParams = 0x800,
    kHasImplicitGenSigParams = 0x1000,
};

enum {
    kReqProtocol = 0, kReqSameType = 1, kReqBaseClass = 2, kReqLayout = 0x1F,
};

enum { kMaxArgs = 8, kMaxProtocols = 16, kMaxSameType = 8 };

// --- iOS 15 runtime entry points we build on -------------------------------

typedef struct { const void *value; uintptr_t state; } MetadataResponse;

// ProtocolClassConstraint is `enum class : bool { Class = false, Any = true }`.
extern const void *swift_getExistentialTypeMetadata(bool classConstraint, const void *superclass,
                                                    size_t numProtocols, const void *const *protocols);
extern const void *swift_getExistentialMetatypeMetadata(const void *instanceType);
extern const void *swift_conformsToProtocol(const void *type, const void *protocol);
extern const void *swift_getDynamicType(void *value, const void *self, bool existentialMetatype);
extern MetadataResponse swift_getAssociatedTypeWitness(uintptr_t request, const void *wtable,
                                                       const void *conformingType, const void *reqBase,
                                                       const void *assocType);
extern MetadataResponse optional_metadata_accessor(uintptr_t request, const void *wrapped)
    __asm__("_$sSqMa");

typedef const void *(*ext_fn)(const void *, const void *const *);
typedef const void *(*by_name_fn)(const char *, size_t, const void *, const void *const *);
typedef const void *(*by_name_state_fn)(size_t, const char *, size_t, const void *, const void *const *);
typedef bool (*cast_fn)(void *, void *, const void *, const void *, size_t);

static void *real_symbol(const char *name, void *self) {
    void *h = dlopen("/usr/lib/swift/libswiftCore.dylib", RTLD_NOLOAD | RTLD_LAZY);
    void *p = h ? dlsym(h, name) : NULL;
    return p == self ? NULL : p;
}

static const void *rel(const void *p) { return (const char *)p + *(const int32_t *)p; }

static void fail(const char *why, const void *shape) {
    os_log_fault(OS_LOG_DEFAULT, "spotifill: unsupported extended existential shape %p: %{public}s", shape, why);
    fprintf(stderr, "spotifill: unsupported extended existential shape %p: %s\n", shape, why);
    abort();
}

// --- Shape parsing ---------------------------------------------------------

typedef struct {
    const void *protocol;     // protocol descriptor P
    const char *assocName;    // associated type name (not NUL-terminated)
    size_t assocNameLen;
    unsigned argIndex;        // generalization parameter index
} SameTypeReq;

typedef struct {
    unsigned special;
    bool anyConstraint;
    size_t numProtocols;
    const void *protocols[kMaxProtocols];  // ProtocolDescriptorRef (low bit = ObjC)
    unsigned numGenParams;
    size_t numSameType;
    SameTypeReq sameType[kMaxSameType];
} ShapeInfo;

// "x" -> 0, "q_" -> 1, "q0_" -> 2, "q1_" -> 3 ...; returns -1 otherwise.
static int depth0_param_index(const char *s) {
    if (strcmp(s, "x") == 0) return 0;
    if (s[0] != 'q') return -1;
    if (strcmp(s, "q_") == 0) return 1;
    char *end;
    long n = strtol(s + 1, &end, 10);
    return (end != s + 1 && strcmp(end, "_") == 0) ? (int)n + 2 : -1;
}

// Parses `<len><name><\x01|\x02 protocol ref>Qyd__` (Self.name, Self at depth 1).
static bool parse_self_assoc(const char *s, SameTypeReq *out) {
    char *end;
    long len = strtol(s, &end, 10);
    if (end == s || len <= 0) return false;
    const char *name = end, *ref = end + len;
    if (ref[0] != 1 && ref[0] != 2) return false;
    if (strcmp(ref + 5, "Qyd__") != 0) return false;
    const void *target = rel(ref + 1);
    if (ref[0] == 2) target = *(const void *const *)target;
    out->protocol = target;
    out->assocName = name;
    out->assocNameLen = (size_t)len;
    return true;
}

static void parse_shape(const void *shapePtr, bool nonUnique, ShapeInfo *info) {
    const uint8_t *shape = (const uint8_t *)shapePtr + (nonUnique ? 4 : 0);
    uint32_t flags = *(const uint32_t *)shape;
    const uint16_t *reqHdr = (const uint16_t *)(shape + 8);
    uint16_t reqParams = reqHdr[0], reqCount = reqHdr[1];
    const uint8_t *p = shape + 16;
    if (flags & kHasTypeExpression) p += 4;
    if (flags & kHasSuggestedValueWitnesses) p += 4;
    uint16_t genParams = 0;
    if (flags & kHasGeneralizationSignature) {
        genParams = ((const uint16_t *)p)[0];
        p += 8;
    }
    size_t paramBytes = (flags & kHasImplicitReqSigParams) ? 0 : reqParams;
    if ((flags & kHasGeneralizationSignature) && !(flags & kHasImplicitGenSigParams)) paramBytes += genParams;
    p += (paramBytes + 3) & ~(size_t)3;

    memset(info, 0, sizeof *info);
    info->special = flags & kSpecialKindMask;
    info->anyConstraint = info->special != kSpecialClass;
    info->numGenParams = genParams;
    if (info->special == kSpecialExplicitLayout) fail("explicit layout", shapePtr);

    // With a generalization signature, its params are depth 0 and Self is depth 1.
    const char *selfName = (flags & kHasGeneralizationSignature) ? "qd__" : "x";
    for (uint16_t i = 0; i < reqCount; i++) {
        const int32_t *req = (const int32_t *)(p + 12 * i);
        unsigned kind = (uint32_t)req[0] & 0x1F;
        const char *param = rel(&req[1]);
        if (strcmp(param, selfName) == 0) {
            if (kind == kReqProtocol) {
                int32_t raw = req[2];
                const void *target = (const char *)&req[2] + (raw & ~3);
                if (raw & 1) target = *(const void *const *)target;
                if (info->numProtocols == kMaxProtocols) fail("too many protocols", shapePtr);
                info->protocols[info->numProtocols++] = (const void *)((uintptr_t)target | ((raw & 2) ? 1 : 0));
            } else if (kind == kReqBaseClass || (kind == kReqLayout && req[2] == 0)) {
                info->anyConstraint = false;  // class-bound; superclass doesn't change layout
            }
        } else if (kind == kReqSameType && (flags & kHasGeneralizationSignature)) {
            int idx = depth0_param_index(param);
            SameTypeReq st;
            if (idx >= 0 && idx < kMaxArgs && info->numSameType < kMaxSameType &&
                parse_self_assoc(rel(&req[2]), &st)) {
                st.argIndex = (unsigned)idx;
                info->sameType[info->numSameType++] = st;
            }
        }
    }
}

static const void *plain_metadata(const ShapeInfo *info) {
    const void *meta = swift_getExistentialTypeMetadata(info->anyConstraint, NULL, info->numProtocols,
                                                        info->protocols);
    if (info->special == kSpecialMetatype) meta = swift_getExistentialMetatypeMetadata(meta);
    return meta;
}

// --- Distinct metadata per (shape, args) + side table -----------------------

typedef struct Constrained {
    struct Constrained *next;
    const void *shape;
    unsigned numArgs;
    const void *args[kMaxArgs];
    const void *metadata;  // our copy (identity for the side table)
    const void *plain;     // the plain existential metadata it was copied from
    ShapeInfo info;
} Constrained;

static os_unfair_lock gLock = OS_UNFAIR_LOCK_INIT;
static Constrained *gConstrained;

static Constrained *find_by_metadata(const void *metadata) {
    for (Constrained *c = gConstrained; c; c = c->next)
        if (c->metadata == metadata) return c;
    return NULL;
}

// Copy of an ExistentialTypeMetadata (including the value-witness pointer before it).
static const void *copy_existential_metadata(const void *meta) {
    const uint8_t *m = meta;
    uint32_t flags = *(const uint32_t *)(m + 8);
    uint32_t numProtocols = *(const uint32_t *)(m + 12);
    bool hasSuperclass = (flags >> 30) & 1;  // ExistentialTypeFlags::HasSuperclassConstraint
    size_t size = 8 + 16 + (hasSuperclass ? 8 : 0) + 8 * (size_t)numProtocols;
    uint8_t *copy = malloc(size);
    memcpy(copy, m - 8, size);
    return copy + 8;
}

static const void *constrained_metadata(const void *shape, bool nonUnique, unsigned numArgs,
                                        const void *const *args) {
    ShapeInfo info;
    parse_shape(shape, nonUnique, &info);
    // Metatypes and requirement-free shapes need no cast checks: share the plain metadata.
    if (info.special == kSpecialMetatype || info.numSameType == 0 || !args || numArgs == 0)
        return plain_metadata(&info);
    if (numArgs > kMaxArgs) numArgs = kMaxArgs;

    os_unfair_lock_lock(&gLock);
    for (Constrained *c = gConstrained; c; c = c->next) {
        if (c->shape == shape && c->numArgs == numArgs &&
            memcmp(c->args, args, numArgs * sizeof *args) == 0) {
            os_unfair_lock_unlock(&gLock);
            return c->metadata;
        }
    }
    os_unfair_lock_unlock(&gLock);

    const void *plain = plain_metadata(&info);  // may re-enter the runtime: no lock held
    Constrained *c = calloc(1, sizeof *c);
    c->shape = shape;
    c->numArgs = numArgs;
    memcpy(c->args, args, numArgs * sizeof *args);
    c->info = info;
    c->metadata = copy_existential_metadata(plain);
    c->plain = plain;

    os_unfair_lock_lock(&gLock);
    for (Constrained *e = gConstrained; e; e = e->next) {  // lost a race: use the winner
        if (e->shape == shape && e->numArgs == numArgs && memcmp(e->args, args, numArgs * sizeof *args) == 0) {
            os_unfair_lock_unlock(&gLock);
            return e->metadata;
        }
    }
    c->next = gConstrained;
    gConstrained = c;
    os_unfair_lock_unlock(&gLock);
    return c->metadata;
}

EXPORT const void *swift_getExtendedExistentialTypeMetadata(const void *nonUniqueShape,
                                                            const void *const *generalizationArgs) {
    static ext_fn real;
    static int looked_up;
    if (!looked_up) {
        real = (ext_fn)real_symbol("swift_getExtendedExistentialTypeMetadata",
                                   (void *)swift_getExtendedExistentialTypeMetadata);
        looked_up = 1;
    }
    if (real) return real(nonUniqueShape, generalizationArgs);  // iOS 16+
    ShapeInfo info;
    parse_shape(nonUniqueShape, true, &info);
    return constrained_metadata(nonUniqueShape, true, info.numGenParams, generalizationArgs);
}

typedef struct { const char *data; uintptr_t length; } TypeNamePair;
extern TypeNamePair swift_getTypeName(const void *type, bool qualified);

static const char *type_name(const void *type, char *buf, size_t size) {
    if (!type) return "(null)";
    TypeNamePair n = swift_getTypeName(type, true);
    snprintf(buf, size, "%.*s", (int)n.length, n.data);
    return buf;
}

// Append-only log in the app's Documents folder (visible in the Files app when the
// patcher enables file sharing). Every line is fsync'd so it survives a crash.
#include <fcntl.h>
#include <stdarg.h>
#include <unistd.h>

static int gLogFd = -2;
static unsigned gLogLines;

__attribute__((visibility("hidden"))) void spotifill_log(const char *fmt, ...);
#define slog spotifill_log

void spotifill_log(const char *fmt, ...) {
    if (gLogFd == -2) {
        char path[1024];
        const char *home = getenv("HOME");
        snprintf(path, sizeof path, "%s/Documents/spotifill.log", home ? home : "/tmp");
        gLogFd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    }
    if (gLogFd < 0 || gLogLines > 2000) return;
    char line[1024];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(line, sizeof line - 1, fmt, ap);
    va_end(ap);
    if (n < 0) return;
    if (n > (int)sizeof line - 2) n = sizeof line - 2;
    line[n++] = '\n';
    write(gLogFd, line, (size_t)n);
    fsync(gLogFd);
    gLogLines++;
}

// --- Mangled-name lookup override -------------------------------------------

static by_name_fn real_by_name(void) {
    static by_name_fn f;
    if (!f) f = (by_name_fn)real_symbol("swift_getTypeByMangledNameInContext", NULL);
    return f;
}

// Handles exactly `<0x0a|0x0b shape-ref> <args> Xj` with an optional `Sg`.
// Returns NULL if the name isn't of that form.
static const void *resolve_extended_name(const char *name, size_t len, const void *ctx,
                                         const void *const *genericArgs) {
    if (len < 7 || (name[0] != 0x0a && name[0] != 0x0b)) return NULL;
    bool optional = len >= 9 && memcmp(name + len - 4, "XjSg", 4) == 0;
    if (!optional && memcmp(name + len - 2, "Xj", 2) != 0) return NULL;
    bool nonUnique = name[0] == 0x0b;
    const void *shape = rel(name + 1);
    const char *argStart = name + 5;
    size_t argLen = len - 5 - (optional ? 4 : 2);

    ShapeInfo info;
    parse_shape(shape, nonUnique, &info);
    const void *args[kMaxArgs] = {0};
    unsigned numArgs = info.numGenParams;
    bool haveArgs = false;
    if (numArgs == 1) {
        args[0] = real_by_name()(argStart, argLen, ctx, genericArgs);
        haveArgs = args[0] != NULL;
    } else if (numArgs > 1 && numArgs <= kMaxArgs && argLen == 5 * numArgs) {
        haveArgs = true;  // one symbolic reference per argument
        for (unsigned i = 0; i < numArgs; i++) {
            if (argStart[5 * i] != 1 && argStart[5 * i] != 2) { haveArgs = false; break; }
            args[i] = real_by_name()(argStart + 5 * i, 5, ctx, genericArgs);
            if (!args[i]) { haveArgs = false; break; }
        }
    }
    const void *meta = haveArgs ? constrained_metadata(shape, nonUnique, numArgs, args)
                                : plain_metadata(&info);
    {
        char a[200], b[200];
        slog("lookup %p len=%zu: args=%u resolved=%d arg0=%s sameTypeReqs=%zu -> %s %p%s", name, len, numArgs,
             haveArgs, type_name(args[0], a, sizeof a), info.numSameType, type_name(meta, b, sizeof b), meta,
             optional ? " (Optional)" : "");
    }
    if (optional) meta = optional_metadata_accessor(0, meta).value;
    return meta;
}

// The patcher rewrites `any P<X>` names to plain `any P` (so the runtime's own
// decoding, e.g. of key paths, works) and saves the originals of names that are
// resolved through this function in the image's Mach-O header padding:
//   "SPFLXJ01", u32 count, u32 pad, {i32 rel->name, i32 rel->original, u32 len}[count], originals...
#include <mach-o/loader.h>

static const uint8_t *find_originals_blob(const void *ptr) {
    static struct { const void *mh; const uint8_t *blob; } cache[8];
    static unsigned cached;
    Dl_info info;
    if (!dladdr(ptr, &info) || !info.dli_fbase) return NULL;
    const struct mach_header_64 *mh = info.dli_fbase;
    os_unfair_lock_lock(&gLock);
    for (unsigned i = 0; i < cached; i++) {
        if (cache[i].mh == mh) {
            const uint8_t *b = cache[i].blob;
            os_unfair_lock_unlock(&gLock);
            return b;
        }
    }
    os_unfair_lock_unlock(&gLock);

    const uint8_t *base = (const uint8_t *)mh;
    uint64_t firstSection = 0;
    const uint8_t *lc = base + sizeof *mh;
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command *cmd = (const void *)lc;
        if (cmd->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const void *)lc;
            const struct section_64 *sect = (const void *)(seg + 1);
            for (uint32_t k = 0; k < seg->nsects; k++)
                if (sect[k].offset && (!firstSection || sect[k].offset < firstSection)) firstSection = sect[k].offset;
        }
        lc += cmd->cmdsize;
    }
    const uint8_t *blob = NULL;
    uint64_t start = (sizeof *mh + mh->sizeofcmds + 7) & ~7ull;
    for (uint64_t o = start; o + 16 <= firstSection; o += 8) {
        if (memcmp(base + o, "SPFLXJ01", 8) == 0) { blob = base + o; break; }
    }
    os_unfair_lock_lock(&gLock);
    if (cached < 8) cache[cached++] = (typeof(cache[0])){mh, blob};
    os_unfair_lock_unlock(&gLock);
    return blob;
}

static const char *original_name(const char *name, size_t *len) {
    const uint8_t *blob = find_originals_blob(name);
    if (!blob) return NULL;
    uint32_t count = *(const uint32_t *)(blob + 8);
    const uint8_t *e = blob + 16;
    for (uint32_t i = 0; i < count; i++, e += 12) {
        if ((const char *)rel(e) == name) {
            *len = *(const uint32_t *)(e + 8);
            return rel(e + 4);
        }
    }
    return NULL;
}

EXPORT const void *swift_getTypeByMangledNameInContext(const char *name, size_t len, const void *ctx,
                                                       const void *const *genericArgs) {
    const void *m = resolve_extended_name(name, len, ctx, genericArgs);
    if (!m) {
        size_t olen;
        const char *orig = original_name(name, &olen);
        if (orig) m = resolve_extended_name(orig, olen, ctx, genericArgs);
    }
    return m ? m : real_by_name()(name, len, ctx, genericArgs);
}

EXPORT const void *swift_getTypeByMangledNameInContextInMetadataState(size_t state, const char *name,
                                                                      size_t len, const void *ctx,
                                                                      const void *const *genericArgs) {
    static by_name_state_fn real;
    if (!real) real = (by_name_state_fn)real_symbol("swift_getTypeByMangledNameInContextInMetadataState", NULL);
    const void *m = resolve_extended_name(name, len, ctx, genericArgs);
    if (!m) {
        size_t olen;
        const char *orig = original_name(name, &olen);
        if (orig) m = resolve_extended_name(orig, olen, ctx, genericArgs);
    }
    return m ? m : real(state, name, len, ctx, genericArgs);
}

// --- Dynamic cast override ---------------------------------------------------

enum { kCastUnconditional = 1, kCastTakeOnSuccess = 2, kCastDestroyOnFailure = 4 };
enum { kReqKindMask = 0x0F, kReqAssociatedTypeAccessFunction = 7 };

// Finds the associated-type requirement `name` in protocol descriptor `proto`.
static const void *assoc_type_requirement(const void *proto, const char *name, size_t nameLen,
                                          const void **reqBase) {
    const uint8_t *p = proto;
    uint32_t numReqSig = *(const uint32_t *)(p + 12);
    uint32_t numReqs = *(const uint32_t *)(p + 16);
    const char *names = rel(p + 20);  // space-separated, in requirement order
    const uint8_t *reqs = p + 24 + 12 * (size_t)numReqSig;
    // The runtime's "requirement base" is one ProtocolRequirement (8 bytes) before
    // the first requirement: witness table slot 0 is the conformance descriptor
    // (WitnessTableFirstRequirementOffset == 1).
    *reqBase = reqs - 8;
    unsigned want = 0;
    bool found = false;
    for (const char *s = names; *s;) {
        const char *e = strchr(s, ' ');
        size_t l = e ? (size_t)(e - s) : strlen(s);
        if (l == nameLen && memcmp(s, name, l) == 0) { found = true; break; }
        want++;
        if (!e) break;
        s = e + 1;
    }
    if (!found) return NULL;
    for (uint32_t i = 0; i < numReqs; i++) {
        const uint8_t *r = reqs + 8 * i;
        if ((*(const uint32_t *)r & kReqKindMask) == kReqAssociatedTypeAccessFunction) {
            if (want == 0) return r;
            want--;
        }
    }
    return NULL;
}

// Crash-report annotation (shows up under "Application Specific Information" for
// libspotifill.dylib), recording the last cast we rejected.
typedef struct {
    uint64_t version, message, signature_string, backtrace, message2, thread, dialog_mode, abort_cause;
} CrashReporterAnnotations;
__attribute__((section("__DATA,__crash_info"), used))
static CrashReporterAnnotations gCRAnnotations = {5, 0, 0, 0, 0, 0, 0, 0};
static char gLastRejection[512];

static bool same_type_name(const void *a, const void *b) {
    if (!a || !b) return false;
    TypeNamePair x = swift_getTypeName(a, true), y = swift_getTypeName(b, true);
    return x.length == y.length && memcmp(x.data, y.data, x.length) == 0;
}

static void note_rejection(const Constrained *c, const void *type, const SameTypeReq *st, const void *actual) {
    char a[160], b[160], d[160];
    snprintf(gLastRejection, sizeof gLastRejection,
             "spotifill: rejected cast of %s to constrained existential: %.*s is %s, expected %s",
             type_name(type, d, sizeof d), st ? (int)st->assocNameLen : 1, st ? st->assocName : "?",
             type_name(actual, a, sizeof a), st ? type_name(c->args[st->argIndex], b, sizeof b) : "?");
    gCRAnnotations.message = (uint64_t)(uintptr_t)gLastRejection;
    os_log(OS_LOG_DEFAULT, "%{public}s", gLastRejection);
}

// Why a constrained cast was refused (for diagnostics).
typedef struct {
    unsigned code;  // 1 no conformance, 2 associated type mismatch
    const void *wt, *actual, *expected, *assocReq;
} CastCheck;

// True if `type` satisfies every `T_i == Self.Assoc` requirement of `c`.
static bool satisfies_same_type(const Constrained *c, const void *type, CastCheck *why) {
    for (size_t i = 0; i < c->info.numSameType; i++) {
        const SameTypeReq *st = &c->info.sameType[i];
        if (st->argIndex >= c->numArgs) continue;
        const void *wt = swift_conformsToProtocol(type, st->protocol);
        if (!wt) {
            *why = (CastCheck){1, NULL, NULL, c->args[st->argIndex], NULL};
            note_rejection(c, type, st, NULL);
            return false;
        }
        const void *reqBase;
        const void *assoc = assoc_type_requirement(st->protocol, st->assocName, st->assocNameLen, &reqBase);
        if (!assoc) continue;  // can't check this one; don't reject on it
        const void *actual = swift_getAssociatedTypeWitness(0, wt, type, reqBase, assoc).value;
        if (actual != c->args[st->argIndex] && !same_type_name(actual, c->args[st->argIndex])) {
            *why = (CastCheck){2, wt, actual, c->args[st->argIndex], assoc};
            note_rejection(c, type, st, actual);
            return false;
        }
    }
    return true;
}

// Put the diagnosis on the clipboard (crash reports may be throttled or not
// show third-party annotations), so it can simply be pasted.
#include <objc/message.h>
#include <objc/runtime.h>

static void report_cast_failure(unsigned code, const void *dyn, const void *actual, const void *expected,
                                const void *srcType, const void *plain, const void *wt, const void *req) {
    static char text[1024];
    char a[200], b[200], c[200], d[200], e[200];
    Dl_info info;
    const void *base = dladdr((const void *)report_cast_failure, &info) ? info.dli_fbase : NULL;
    snprintf(text, sizeof text,
             "spotifill: refused constrained cast, code=%u (1=no conformance 2=assoc mismatch 3=runtime refused)\n"
             "source=%s\ndynamic=%s\nassoc found=%s\nexpected=%s\nplain=%s\n"
             "ptrs dyn=%p actual=%p expected=%p plain=%p wt=%p req=%p spotifill=%p",
             code, type_name(srcType, a, sizeof a), type_name(dyn, b, sizeof b), type_name(actual, c, sizeof c),
             type_name(expected, d, sizeof d), type_name(plain, e, sizeof e), dyn, actual, expected, plain, wt,
             req, base);
    os_log(OS_LOG_DEFAULT, "%{public}s", text);
    slog("%s", text);
}

extern const void *swift_getObjectType(const void *object);

enum { kMetadataKindExistential = 0x303 };

// The concrete type of the value in `src` (of static type `srcType`). iOS 15's
// swift_getDynamicType returns the existential type itself for class-bound
// existentials, so open existential containers here:
//   class-bound:  [object, witness tables...]           -> object's class
//   opaque:       [buffer x3, type metadata, wtables...] -> stored metadata
static const void *dynamic_type(void *src, const void *srcType) {
    const uintptr_t *md = srcType;
    if (md && md[0] == kMetadataKindExistential) {
        uint32_t flags = *(const uint32_t *)((const uint8_t *)srcType + 8);
        bool anyConstraint = (flags >> 31) & 1;  // ExistentialTypeFlags::ClassConstraint: 0 = class
        unsigned special = (flags >> 24) & 0x3F; // SpecialProtocol (Error, ...)
        if (special == 0) {
            if (!anyConstraint) {
                const void *object = *(const void *const *)src;
                return object ? swift_getObjectType(object) : NULL;
            }
            const void *inner = ((const void *const *)src)[3];
            if (inner) return inner;
        }
    }
    return swift_getDynamicType(src, srcType, false);
}

static char gLastDecision[512];

EXPORT bool swift_dynamicCast(void *dest, void *src, const void *srcType, const void *targetType, size_t flags) {
    static cast_fn real;
    if (!real) real = (cast_fn)real_symbol("swift_dynamicCast", (void *)swift_dynamicCast);

    os_unfair_lock_lock(&gLock);
    Constrained *c = find_by_metadata(targetType);
    os_unfair_lock_unlock(&gLock);
    if (!c) return real(dest, src, srcType, targetType, flags);
    slog("cast to constrained %p (flags %zu)", targetType, flags);

    // Decide on the associated-type constraint ourselves, then let the old runtime
    // do the plain protocol cast against the original metadata (same layout) so it
    // never sees our copy.
    const void *dyn = dynamic_type(src, srcType);
    CastCheck why = {0};
    if (dyn && !satisfies_same_type(c, dyn, &why)) {
        report_cast_failure(why.code, dyn, why.actual, why.expected, srcType, c->plain, why.wt, why.assocReq);
        if (flags & kCastUnconditional) {
            fprintf(stderr, "%s\n", gLastRejection);
            abort();
        }
        if (flags & kCastDestroyOnFailure) {
            const void *const *vwt = ((const void *const *)srcType)[-1];
            ((void (*)(void *, const void *))vwt[1])(src, srcType);  // destroy
        }
        return false;
    }
    bool ok = real(dest, src, srcType, c->plain, flags);
    {
        char a[200], b[200];
        slog("cast %s (dynamic %s) to constrained %p: check passed, runtime %s", type_name(srcType, a, sizeof a),
             type_name(dyn, b, sizeof b), targetType, ok ? "ok" : "REFUSED");
    }
    if (!ok) report_cast_failure(3, dyn, NULL, c->args[0], srcType, c->plain, NULL, targetType);
    char a[160], b[160];
    snprintf(gLastDecision, sizeof gLastDecision, "spotifill: last constrained cast: %s (dynamic %s) -> %s",
             type_name(srcType, a, sizeof a), type_name(dyn, b, sizeof b), ok ? "ok" : "FAILED in runtime");
    gCRAnnotations.message = (uint64_t)(uintptr_t)gLastDecision;
    os_log(OS_LOG_DEFAULT, "%{public}s", gLastDecision);
    return ok;
}
