// swift_getExtendedExistentialTypeMetadata for the iOS 15 (Swift 5.5) runtime.
//
// Swift 5.7 added "extended existentials" (`any P<T>`, `any ~Copyable`, ...)
// with their own metadata kind. The iOS 15 runtime has neither the entry point
// nor the metadata kind. We return the metadata of the *plain* existential
// built from the same protocols instead: its layout (inline buffer, type
// metadata, one witness table per Swift protocol), value witnesses and
// witness-table order are identical, so code that stores, copies, opens or
// destroys the existential behaves the same. What is lost is type identity:
// `any P<Int>` and `any P<String>` share metadata, so dynamic casts *to* a
// constrained existential only check the protocol, not the associated types.
//
// Shape layout (swift/ABI/Metadata.h, TargetNonUniqueExtendedExistentialTypeShape):
//   int32  UniqueCache (relative)
//   --- TargetExtendedExistentialTypeShape ---
//   uint32 Flags
//   int32  ExistentialType (relative mangled name)
//   GenericContextDescriptorHeader ReqSigHeader  {u16 params, reqs, keyargs, flags}
//   trailing: [TypeExpression i32] [SuggestedValueWitnesses i32] [GenSigHeader 8B]
//             [GenericParamDescriptor u8 x (implicit ? 0 : n), padded to 4]
//             GenericRequirementDescriptor x ReqSig.reqs, then x GenSig.reqs
//
// Verified against all five shapes Spotify 9.1.82 uses (see tools/dump_ext_shape.py).

#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <os/log.h>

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
    kReqProtocol = 0, kReqSameType = 1, kReqBaseClass = 2, kReqSameConformance = 3,
    kReqSameShape = 4, kReqInvertedProtocols = 5, kReqLayout = 0x1F,
};

// ProtocolClassConstraint is `enum class : bool { Class = false, Any = true }`.
extern const void *swift_getExistentialTypeMetadata(_Bool classConstraint, const void *superclass,
                                                    size_t numProtocols, const void *const *protocols);
extern const void *swift_getExistentialMetatypeMetadata(const void *instanceType);

typedef const void *(*ext_fn)(const void *, const void *const *);

static const void *resolve_rel(const int32_t *p) { return (const char *)p + *p; }

static void fail(const char *why, const void *shape) {
    os_log_fault(OS_LOG_DEFAULT, "spotifill: unsupported extended existential shape %p: %{public}s", shape, why);
    fprintf(stderr, "spotifill: unsupported extended existential shape %p: %s\n", shape, why);
    abort();
}

EXPORT const void *swift_getExtendedExistentialTypeMetadata(const void *nonUniqueShape,
                                                            const void *const *generalizationArgs) {
    // On iOS 16+ the real runtime has this entry point; prefer it.
    static ext_fn real;
    static int looked_up;
    if (!looked_up) {
        void *h = dlopen("/usr/lib/swift/libswiftCore.dylib", RTLD_NOLOAD | RTLD_LAZY);
        if (h) real = (ext_fn)dlsym(h, "swift_getExtendedExistentialTypeMetadata");
        if (real == swift_getExtendedExistentialTypeMetadata) real = NULL;
        looked_up = 1;
    }
    if (real) return real(nonUniqueShape, generalizationArgs);

    const uint8_t *shape = (const uint8_t *)nonUniqueShape + 4;  // skip UniqueCache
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
    size_t paramBytes = ((flags & kHasImplicitReqSigParams) ? 0 : reqParams);
    if ((flags & kHasGeneralizationSignature) && !(flags & kHasImplicitGenSigParams))
        paramBytes += genParams;
    p += (paramBytes + 3) & ~(size_t)3;

    // With a generalization signature, its params are depth 0 and Self is depth 1.
    const char *selfName = (flags & kHasGeneralizationSignature) ? "qd__" : "x";

    unsigned special = flags & kSpecialKindMask;
    if (special == kSpecialExplicitLayout) fail("explicit layout", nonUniqueShape);
    _Bool anyConstraint = special != kSpecialClass;

    const void *protocols[16];
    size_t n = 0;
    for (uint16_t i = 0; i < reqCount; i++) {
        const int32_t *req = (const int32_t *)(p + 12 * i);
        unsigned kind = (uint32_t)req[0] & 0x1F;
        const char *param = resolve_rel(&req[1]);
        if (strcmp(param, selfName) != 0) continue;  // e.g. Self.Element == T
        switch (kind) {
        case kReqProtocol: {
            int32_t raw = req[2];
            const void *target = (const char *)&req[2] + (raw & ~3);
            if (raw & 1) target = *(const void *const *)target;  // indirect
            uintptr_t ref = (uintptr_t)target | ((raw & 2) ? 1 : 0);  // ObjC protocol bit
            if (n == sizeof protocols / sizeof *protocols) fail("too many protocols", nonUniqueShape);
            protocols[n++] = (const void *)ref;
            break;
        }
        case kReqLayout:
            if (req[2] == 0) anyConstraint = 0;  // LayoutKind::Class
            break;
        case kReqBaseClass:
            anyConstraint = 0;  // superclass does not change the container layout
            break;
        default:
            break;  // inverted protocols (~Copyable) etc. don't affect layout
        }
    }

    const void *meta = swift_getExistentialTypeMetadata(anyConstraint, NULL, n, protocols);
    if (special == kSpecialMetatype) meta = swift_getExistentialMetatypeMetadata(meta);
    return meta;
}
