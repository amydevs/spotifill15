// Foundation's Duration format styles (iOS 16) on iOS 15.
//
// Duration is @frozen (two words), so Spotify passes it in registers; SFDuration
// mirrors it. The style types are resilient in Foundation, so Spotify only uses
// them through metadata, the static members below and their FormatStyle
// conformance, all of which are aliased to the original symbols in aliases.txt.
// Formatting itself is done with DateComponentsFormatter / plain arithmetic.

import Foundation

@frozen
public struct SFDuration: Sendable {
    public var low: UInt64
    public var high: Int64

    /// Whole seconds (truncated) and the remaining attoseconds.
    var components: (seconds: Int64, attoseconds: Int64) {
        let r = Int64(1_000_000_000_000_000_000).dividingFullWidth((high: high, low: low))
        return (r.quotient, r.remainder)
    }

    var timeInterval: Double {
        let c = components
        return Double(c.seconds) + Double(c.attoseconds) / 1e18
    }
}

// MARK: Units style

public struct SFDurationUnit: Hashable, Codable {
    var raw: Int  // NSCalendar.Unit raw value
}

public struct SFDurationUnitWidth: Hashable, Codable {
    var raw: Int  // 0 wide, 1 abbreviated, 2 condensedAbbreviated, 3 narrow
}

public struct SFZeroValueUnitsDisplayStrategy: Hashable, Codable {
    var show: Bool
}

public struct SFFractionalPartDisplayStrategy: Hashable, Codable {
    var show: Bool
}

public struct SFDurationUnitsFormatStyle: FormatStyle {
    var allowedUnits: Set<SFDurationUnit>
    var width: SFDurationUnitWidth
    var maximumUnitCount: Int?
    var zeroValueUnits: SFZeroValueUnitsDisplayStrategy
    var valueLength: Int?
    var fractionalPart: SFFractionalPartDisplayStrategy

    public func format(_ value: SFDuration) -> String {
        let f = formatter()
        let seconds = fractionalPart.show ? value.timeInterval : value.timeInterval.rounded(.towardZero)
        return f.string(from: seconds) ?? ""
    }

    /// One configured formatter per style and thread (formatters are costly to
    /// create; per-thread so a configured instance is never shared).
    private func formatter() -> DateComponentsFormatter {
        let units = UInt(allowedUnits.reduce(0) { $0 | $1.raw })
        let key = "spotifill.dcf.\(units).\(width.raw).\(maximumUnitCount ?? -1).\(zeroValueUnits.show)"
        let cache = Thread.current.threadDictionary
        if let f = cache[key] as? DateComponentsFormatter { return f }
        let f = DateComponentsFormatter()
        f.allowedUnits = NSCalendar.Unit(rawValue: units)
        switch width.raw {
        case 0: f.unitsStyle = .full
        case 1: f.unitsStyle = .abbreviated
        case 2: f.unitsStyle = .brief
        default: f.unitsStyle = .abbreviated
        }
        if let maximumUnitCount { f.maximumUnitCount = maximumUnitCount }
        f.zeroFormattingBehavior = zeroValueUnits.show ? .pad : .dropAll
        cache[key] = f
        return f
    }
}

// MARK: Time style

public struct SFDurationTimePattern: Hashable, Codable {
    var raw: Int  // 0 minuteSecond, 1 hourMinuteSecond, 2 hourMinute
}

public struct SFDurationTimeFormatStyle: FormatStyle {
    var pattern: SFDurationTimePattern

    public func format(_ value: SFDuration) -> String {
        let total = max(0, value.components.seconds)
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        func pad(_ n: Int64) -> String { n < 10 ? "0\(n)" : "\(n)" }
        switch pattern.raw {
        case 0: return "\(total / 60):\(pad(s))"
        case 2: return "\(h):\(pad(m))"
        default: return "\(h):\(pad(m)):\(pad(s))"
        }
    }
}

// MARK: Static members and entry points (exported under Foundation's names)

extension SFDurationUnit {
    public static var spotifill_hours: SFDurationUnit {
        @_silgen_name("$ss8DurationV10FoundationE16UnitsFormatStyleV4UnitV5hoursAGvgZ")
        get { SFDurationUnit(raw: Int(NSCalendar.Unit.hour.rawValue)) }
    }
    public static var spotifill_minutes: SFDurationUnit {
        @_silgen_name("$ss8DurationV10FoundationE16UnitsFormatStyleV4UnitV7minutesAGvgZ")
        get { SFDurationUnit(raw: Int(NSCalendar.Unit.minute.rawValue)) }
    }
    public static var spotifill_seconds: SFDurationUnit {
        @_silgen_name("$ss8DurationV10FoundationE16UnitsFormatStyleV4UnitV7secondsAGvgZ")
        get { SFDurationUnit(raw: Int(NSCalendar.Unit.second.rawValue)) }
    }
}

extension SFDurationUnitWidth {
    public static var spotifill_wide: SFDurationUnitWidth {
        @_silgen_name("$ss8DurationV10FoundationE16UnitsFormatStyleV9UnitWidthV4wideAGvgZ")
        get { SFDurationUnitWidth(raw: 0) }
    }
    public static var spotifill_narrow: SFDurationUnitWidth {
        @_silgen_name("$ss8DurationV10FoundationE16UnitsFormatStyleV9UnitWidthV6narrowAGvgZ")
        get { SFDurationUnitWidth(raw: 3) }
    }
}

extension SFZeroValueUnitsDisplayStrategy {
    public static var spotifill_hide: SFZeroValueUnitsDisplayStrategy {
        @_silgen_name("$ss8DurationV10FoundationE16UnitsFormatStyleV09ZeroValueC15DisplayStrategyV4hideAGvgZ")
        get { SFZeroValueUnitsDisplayStrategy(show: false) }
    }
}

extension SFFractionalPartDisplayStrategy {
    public static var spotifill_hide: SFFractionalPartDisplayStrategy {
        @_silgen_name("$ss8DurationV10FoundationE16UnitsFormatStyleV29FractionalPartDisplayStrategyV4hideAGvgZ")
        get { SFFractionalPartDisplayStrategy(show: false) }
    }
}

extension SFDurationTimePattern {
    public static var spotifill_minuteSecond: SFDurationTimePattern {
        @_silgen_name("$ss8DurationV10FoundationE15TimeFormatStyleV7PatternV12minuteSecondAGvgZ")
        get { SFDurationTimePattern(raw: 0) }
    }
    public static var spotifill_hourMinuteSecond: SFDurationTimePattern {
        @_silgen_name("$ss8DurationV10FoundationE15TimeFormatStyleV7PatternV16hourMinuteSecondAGvgZ")
        get { SFDurationTimePattern(raw: 1) }
    }
}

extension SFDurationTimeFormatStyle {
    // Duration.TimeFormatStyle.locale(_:): the time pattern doesn't depend on the locale here.
    @_silgen_name("$ss8DurationV10FoundationE15TimeFormatStyleV6localeyAeC6LocaleVF")
    public func spotifill_locale(_ locale: Locale) -> SFDurationTimeFormatStyle { self }
}

extension FormatStyle where Self == SFDurationTimeFormatStyle {
    // static FormatStyle<Duration.TimeFormatStyle>.time(pattern:)
    @_silgen_name("$s10Foundation11FormatStylePAAs8DurationVAAE04TimebC0VRszrlE4time7patternA2G7PatternV_tFZ")
    public static func spotifill_time(pattern: SFDurationTimePattern) -> Self {
        SFDurationTimeFormatStyle(pattern: pattern)
    }
}

extension FormatStyle where Self == SFDurationUnitsFormatStyle {
    // static FormatStyle<Duration.UnitsFormatStyle>.units(allowed:width:maximumUnitCount:zeroValueUnits:valueLength:fractionalPart:)
    @_silgen_name("$s10Foundation11FormatStylePAAs8DurationVAAE05UnitsbC0VRszrlE5units7allowed5width16maximumUnitCount09zeroValueE011valueLength14fractionalPartAGShyAG0J0VG_AG0J5WidthVSiSgAG04ZeromE15DisplayStrategyVAtG010FractionalqtU0VtFZ")
    public static func spotifill_units(allowed: Set<SFDurationUnit>, width: SFDurationUnitWidth,
                                       maximumUnitCount: Int?, zeroValueUnits: SFZeroValueUnitsDisplayStrategy,
                                       valueLength: Int?, fractionalPart: SFFractionalPartDisplayStrategy) -> Self {
        SFDurationUnitsFormatStyle(allowedUnits: allowed, width: width, maximumUnitCount: maximumUnitCount,
                                   zeroValueUnits: zeroValueUnits, valueLength: valueLength,
                                   fractionalPart: fractionalPart)
    }
}

extension SFDuration {
    // Duration.formatted<S: FormatStyle>(_:) where S.FormatInput == Duration
    @_silgen_name("$ss8DurationV10FoundationE9formattedy12FormatOutputQzxAC0D5StyleRzAB0D5InputRtzlF")
    public func spotifill_formatted<S: FormatStyle>(_ style: S) -> S.FormatOutput where S.FormatInput == SFDuration {
        style.format(self)
    }
}
