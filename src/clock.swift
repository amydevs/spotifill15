// Same-layout stand-ins for ContinuousClock (empty struct) and
// ContinuousClock.Instant (one Duration = two words). Their metadata backs the
// `ContinuousClock` / `ContinuousClock.Instant` metadata accessors in duration.c,
// and the Instant's nominal type descriptor is aliased to
// `$ss15ContinuousClockV7InstantVMn` at link time (see Makefile).

public struct SpotifillContinuousClock {
    public init() {}
}

public struct SpotifillContinuousClockInstant {
    var low: UInt64
    var high: Int64
}

@_cdecl("spotifill_continuousclock_metadata")
func spotifillContinuousClockMetadata() -> UnsafeRawPointer {
    unsafeBitCast(SpotifillContinuousClock.self as Any.Type, to: UnsafeRawPointer.self)
}

@_cdecl("spotifill_continuousclock_instant_metadata")
func spotifillContinuousClockInstantMetadata() -> UnsafeRawPointer {
    unsafeBitCast(SpotifillContinuousClockInstant.self as Any.Type, to: UnsafeRawPointer.self)
}
