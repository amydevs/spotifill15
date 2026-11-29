// Same-layout stand-ins for ContinuousClock (empty struct) and
// ContinuousClock.Instant (one Duration = two words). Their metadata backs the
// `ContinuousClock` / `ContinuousClock.Instant` metadata accessors in duration.c;
// the Instant's nominal type descriptor is aliased in src/aliases.txt.
//
// Swift 5.7's Clock / InstantProtocol / DurationProtocol don't exist on iOS 15.
// Spotify only reaches them through ContinuousClock's conformances (witness
// tables) and the protocols' dispatch thunks, so SFClock / SFInstantProtocol
// stand in, with those conformances and thunks aliased to the originals.

public protocol SFDurationProtocol: Comparable, AdditiveArithmetic, Sendable {}

public protocol SFInstantProtocol: Comparable, Hashable, Sendable {
    associatedtype Duration: SFDurationProtocol
    func advanced(by duration: Duration) -> Self
    func duration(to other: Self) -> Duration
}

public protocol SFClock: Sendable {
    associatedtype Duration
    associatedtype Instant: SFInstantProtocol where Instant.Duration == Duration
    var now: Instant { get }
    var minimumResolution: Duration { get }
    func sleep(until deadline: Instant, tolerance: Duration?) async throws
}

extension SFDuration: SFDurationProtocol, Hashable {
    init(attoseconds: (high: Int64, low: UInt64)) {
        self.init(low: attoseconds.low, high: attoseconds.high)
    }

    public static var zero: SFDuration { SFDuration(low: 0, high: 0) }

    public static func + (a: SFDuration, b: SFDuration) -> SFDuration {
        let (low, carry) = a.low.addingReportingOverflow(b.low)
        return SFDuration(low: low, high: a.high &+ b.high &+ (carry ? 1 : 0))
    }

    public static func - (a: SFDuration, b: SFDuration) -> SFDuration {
        let (low, borrow) = a.low.subtractingReportingOverflow(b.low)
        return SFDuration(low: low, high: a.high &- b.high &- (borrow ? 1 : 0))
    }

    public static func < (a: SFDuration, b: SFDuration) -> Bool {
        a.high != b.high ? a.high < b.high : a.low < b.low
    }

    public static func == (a: SFDuration, b: SFDuration) -> Bool {
        a.high == b.high && a.low == b.low
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(low)
        hasher.combine(high)
    }

    /// Nanoseconds, clamped to 0 ... UInt64.max.
    var nanoseconds: UInt64 {
        if high < 0 { return 0 }
        let r = Int64(1_000_000_000).dividingFullWidth((high: high, low: low))
        return r.quotient < 0 ? 0 : UInt64(r.quotient)
    }
}

public struct SpotifillContinuousClock: SFClock {
    public typealias Duration = SFDuration
    public typealias Instant = SpotifillContinuousClockInstant

    public init() {}

    public var now: SpotifillContinuousClockInstant {
        SpotifillContinuousClockInstant(duration: spotifill_continuous_now())
    }

    public var minimumResolution: SFDuration { SFDuration(low: 1_000_000_000, high: 0) }  // 1 ns

    public func sleep(until deadline: SpotifillContinuousClockInstant, tolerance: SFDuration?) async throws {
        let remaining = now.duration(to: deadline)
        if remaining > .zero { try await Task.sleep(nanoseconds: remaining.nanoseconds) }
    }
}

public struct SpotifillContinuousClockInstant: SFInstantProtocol {
    var low: UInt64
    var high: Int64

    init(duration: SFDuration) {
        low = duration.low
        high = duration.high
    }

    var duration: SFDuration { SFDuration(low: low, high: high) }

    public func advanced(by d: SFDuration) -> SpotifillContinuousClockInstant {
        SpotifillContinuousClockInstant(duration: duration + d)
    }

    public func duration(to other: SpotifillContinuousClockInstant) -> SFDuration {
        other.duration - duration
    }

    public static func < (a: Self, b: Self) -> Bool { a.duration < b.duration }
    public static func == (a: Self, b: Self) -> Bool { a.duration == b.duration }
    public func hash(into hasher: inout Hasher) { hasher.combine(duration) }
}

extension SFClock where Self == SpotifillContinuousClock {
    // static Clock<ContinuousClock>.continuous
    public static var spotifill_continuous: SpotifillContinuousClock {
        @_silgen_name("$ss5ClockPss010ContinuousA0VRszrlE10continuousADvgZ")
        get { SpotifillContinuousClock() }
    }
}

// ContinuousClock.now (C, in duration.c): attoseconds since boot, two words.
@_silgen_name("$ss15ContinuousClockV3nowAB7InstantVvg")
func spotifill_continuous_now() -> SFDuration

@_cdecl("spotifill_continuousclock_metadata")
func spotifillContinuousClockMetadata() -> UnsafeRawPointer {
    unsafeBitCast(SpotifillContinuousClock.self as Any.Type, to: UnsafeRawPointer.self)
}

@_cdecl("spotifill_continuousclock_instant_metadata")
func spotifillContinuousClockInstantMetadata() -> UnsafeRawPointer {
    unsafeBitCast(SpotifillContinuousClockInstant.self as Any.Type, to: UnsafeRawPointer.self)
}
