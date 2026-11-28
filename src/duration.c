// Swift 5.7 Duration (libswiftCore) and ContinuousClock (libswift_Concurrency)
// for the iOS 15 runtime, which predates both.
//
// Duration is `struct { _low: UInt64, _high: Int64 }`, an Int128 count of
// attoseconds; ContinuousClock.Instant wraps one Duration. Both are passed and
// returned in two GPRs, which is exactly how arm64 C passes and returns a
// 16-byte struct. Static members of these non-generic structs take no self;
// instance methods take self after the other arguments (verified by compiling
// a same-shaped struct with the theos Swift 5.8 toolchain).
//
// 128-bit division/conversion use compiler-rt builtins (__divti3, __fixdfti,
// ...) that iOS 15's libSystem exports.
#include <stdint.h>
#include <stdbool.h>
#include <time.h>

#define EXPORT __attribute__((visibility("default")))
#define SWIFT_NAME(sym) __asm__("_" sym)

typedef struct {
    uint64_t low;
    int64_t high;
} Duration;

typedef struct {
    int64_t seconds;
    int64_t attoseconds;
} DurationComponents;

static const __int128 kAttosPerSecond = (__int128)1000000000000000000LL;

static inline __int128 to_i128(Duration d) {
    return (__int128)(((unsigned __int128)(uint64_t)d.high << 64) | d.low);
}

static inline Duration from_i128(__int128 v) {
    return (Duration){(uint64_t)v, (int64_t)(v >> 64)};
}

// static Duration.zero.getter
EXPORT Duration duration_zero(void) SWIFT_NAME("$ss8DurationV4zeroABvgZ");
Duration duration_zero(void) { return (Duration){0, 0}; }

// static Duration.+ infix(_:_:)
EXPORT Duration duration_add(Duration a, Duration b) SWIFT_NAME("$ss8DurationV1poiyA2B_ABtFZ");
Duration duration_add(Duration a, Duration b) { return from_i128(to_i128(a) + to_i128(b)); }

// static Duration.< infix(_:_:)
EXPORT bool duration_lt(Duration a, Duration b) SWIFT_NAME("$ss8DurationV1loiySbAB_ABtFZ");
bool duration_lt(Duration a, Duration b) { return to_i128(a) < to_i128(b); }

// Duration.components.getter -> (seconds: Int64, attoseconds: Int64), truncating like the stdlib.
EXPORT DurationComponents duration_components(Duration d)
    SWIFT_NAME("$ss8DurationV10componentss5Int64V7seconds_AE11attosecondstvg");
DurationComponents duration_components(Duration d) {
    __int128 v = to_i128(d);
    return (DurationComponents){(int64_t)(v / kAttosPerSecond), (int64_t)(v % kAttosPerSecond)};
}

// static Duration.seconds(_: Double)
EXPORT Duration duration_seconds_double(double s) SWIFT_NAME("$ss8DurationV7secondsyABSdFZ");
Duration duration_seconds_double(double s) { return from_i128((__int128)(s * 1e18)); }

// ContinuousClock.init(): an empty struct, nothing to return.
EXPORT void continuous_clock_init(void) SWIFT_NAME("$ss15ContinuousClockVABycfC");
void continuous_clock_init(void) {}

// ContinuousClock.now.getter. The Swift runtime reads CLOCK_MONOTONIC_RAW for the
// continuous clock on Darwin (it keeps counting while the device sleeps).
EXPORT Duration continuous_clock_now(void) SWIFT_NAME("$ss15ContinuousClockV3nowAB7InstantVvg");
Duration continuous_clock_now(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC_RAW, &ts);
    return from_i128((__int128)ts.tv_sec * kAttosPerSecond + (__int128)ts.tv_nsec * 1000000000);
}

// ContinuousClock.Instant.duration(to:) == other - self (other first, self last).
EXPORT Duration continuous_instant_duration_to(Duration other, Duration self)
    SWIFT_NAME("$ss15ContinuousClockV7InstantV8duration2tos8DurationVAD_tF");
Duration continuous_instant_duration_to(Duration other, Duration self) {
    return from_i128(to_i128(other) - to_i128(self));
}

// Type metadata accessors: ContinuousClock and ContinuousClock.Instant are backed
// by same-layout Swift structs defined in clock.swift.
typedef struct {
    const void *metadata;
    uintptr_t state;
} MetadataResponse;

extern const void *spotifill_continuousclock_metadata(void);
extern const void *spotifill_continuousclock_instant_metadata(void);

EXPORT MetadataResponse continuous_clock_Ma(uintptr_t req) SWIFT_NAME("$ss15ContinuousClockVMa");
MetadataResponse continuous_clock_Ma(uintptr_t req) {
    return (MetadataResponse){spotifill_continuousclock_metadata(), 0};
}

EXPORT MetadataResponse continuous_instant_Ma(uintptr_t req) SWIFT_NAME("$ss15ContinuousClockV7InstantVMa");
MetadataResponse continuous_instant_Ma(uintptr_t req) {
    return (MetadataResponse){spotifill_continuousclock_instant_metadata(), 0};
}
