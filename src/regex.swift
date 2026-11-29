// Swift Regex (_StringProcessing, iOS 16) on iOS 15, backed by NSRegularExpression.
//
// libswift_StringProcessing doesn't exist on iOS 15. Spotify uses regex literals
// (compiled to Regex(_regexString:version:)), firstMatch(in:), ignoresCase(),
// matches(of:), contains(_:), Match.range and capture access through
// Match[dynamicMember:]. SFRegex<Output> / SFRegex.Match mirror the generic
// structure of Regex<Output> / Regex<Output>.Match so the generic calling
// convention lines up; their type descriptors, the RegexComponent conformance and
// the `regex` dispatch thunk are aliased to the originals in aliases.txt.
//
// Supported outputs: Substring, or tuples whose elements are Substring /
// Substring? (whole match + captures), which is what regex literals produce.
// Swift regex literal syntax is close to ICU's for the common subset.

import Foundation

/// Compiled expressions, shared across evaluations of the same literal
/// (NSRegularExpression is immutable and thread-safe; NSCache is thread-safe).
enum SFRegexCache {
    private static let cache: NSCache<NSString, NSRegularExpression> = {
        let c = NSCache<NSString, NSRegularExpression>()
        c.countLimit = 256
        return c
    }()

    static func compiled(_ pattern: String, _ options: NSRegularExpression.Options) -> NSRegularExpression? {
        let key = "\(options.rawValue):\(pattern)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        cache.setObject(re, forKey: key)
        return re
    }
}

public protocol SFRegexComponent {
    associatedtype RegexOutput
    var regex: SFRegex<RegexOutput> { get }
}

public struct SFRegex<Output>: SFRegexComponent {
    let pattern: String
    let options: NSRegularExpression.Options
    let compiled: NSRegularExpression?

    init(pattern: String, options: NSRegularExpression.Options) {
        self.pattern = pattern
        self.options = options
        self.compiled = SFRegexCache.compiled(pattern, options)
        if compiled == nil { NSLog("spotifill: unsupported regex literal: %@", pattern) }
    }

    public var regex: SFRegex<Output> { self }

    public struct Match {
        let output: Output
        let range: Range<String.Index>
    }

    func allMatches(in input: Substring, firstOnly: Bool) -> [Match] {
        guard let compiled else { return [] }
        let base = input.base
        let searchRange = NSRange(input.startIndex..<input.endIndex, in: base)
        var out: [Match] = []
        compiled.enumerateMatches(in: base, options: [], range: searchRange) { result, _, stop in
            guard let result, let range = Range(result.range, in: base) else { return }
            out.append(Match(output: makeOutput(result, base), range: range))
            if firstOnly { stop.pointee = true }
        }
        return out
    }

    func makeOutput(_ result: NSTextCheckingResult, _ base: String) -> Output {
        func capture(_ i: Int) -> Substring? {
            guard i < result.numberOfRanges, let r = Range(result.range(at: i), in: base) else { return nil }
            return base[r]
        }
        if Output.self == Substring.self {
            return capture(0)! as! Output
        }
        // Tuple output: fill each element (Substring or Substring?) in place.
        let md = unsafeBitCast(Output.self as Any.Type, to: UnsafePointer<Int>.self)
        guard md[0] == 0x301 else { fatalError("spotifill: unsupported Regex output type \(Output.self)") }
        let count = md[1]
        let elements = UnsafeRawPointer(md + 3)  // {type, offset} pairs after kind, count, labels
        let storage = UnsafeMutablePointer<Output>.allocate(capacity: 1)
        defer { storage.deallocate() }
        let raw = UnsafeMutableRawPointer(storage)
        let substringType = unsafeBitCast(Substring.self as Any.Type, to: UnsafeRawPointer.self)
        let optionalType = unsafeBitCast(Substring?.self as Any.Type, to: UnsafeRawPointer.self)
        for i in 0..<count {
            let type = elements.load(fromByteOffset: i * 16, as: UnsafeRawPointer.self)
            let offset = elements.load(fromByteOffset: i * 16 + 8, as: Int.self)
            if type == substringType {
                (raw + offset).initializeMemory(as: Substring.self, repeating: capture(i) ?? "", count: 1)
            } else if type == optionalType {
                (raw + offset).initializeMemory(as: Substring?.self, repeating: capture(i), count: 1)
            } else {
                fatalError("spotifill: unsupported Regex capture type in \(Output.self)")
            }
        }
        return storage.move()
    }
}

extension SFRegex {
    // Regex.init(_regexString:version:) — what regex literals compile to.
    // Exported as $s17_StringProcessing5RegexV06_regexA07versionACyxGSS_SitcfC via src/aliases.txt
    // (@_silgen_name is ignored on initializers).
    public init(spotifill_regexString pattern: String, version: Int) {
        self.init(pattern: pattern, options: [])
    }

    // Regex.ignoresCase(_:)
    @_silgen_name("$s17_StringProcessing5RegexV11ignoresCaseyACyxGSbF")
    public func spotifill_ignoresCase(_ ignoresCase: Bool) -> SFRegex<Output> {
        var options = self.options
        if ignoresCase { options.insert(.caseInsensitive) } else { options.remove(.caseInsensitive) }
        return SFRegex(pattern: pattern, options: options)
    }

    // Regex.wholeMatch(in: Substring) throws -> Match?
    @_silgen_name("$s17_StringProcessing5RegexV10wholeMatch2inAC0E0Vyx_GSgSs_tKF")
    public func spotifill_wholeMatch(in input: Substring) throws -> Match? {
        guard let compiled else { return nil }
        let base = input.base
        let range = NSRange(input.startIndex..<input.endIndex, in: base)
        guard let result = compiled.firstMatch(in: base, options: [.anchored], range: range),
              result.range == range, let r = Range(result.range, in: base) else { return nil }
        return Match(output: makeOutput(result, base), range: r)
    }

    // Regex.firstMatch(in: Substring) throws -> Match?
    @_silgen_name("$s17_StringProcessing5RegexV10firstMatch2inAC0E0Vyx_GSgSs_tKF")
    public func spotifill_firstMatch(in input: Substring) throws -> Match? {
        allMatches(in: input, firstOnly: true).first
    }
}

extension SFRegex.Match {
    // Regex.Match.range
    public var spotifill_range: Range<String.Index> {
        @_silgen_name("$s17_StringProcessing5RegexV5MatchV5rangeSnySS5IndexVGvg")
        get { range }
    }

    // Regex.Match[dynamicMember: KeyPath<Output, T>]
    public subscript<T>(spotifill_dynamicMember keyPath: KeyPath<Output, T>) -> T {
        @_silgen_name("$s17_StringProcessing5RegexV5MatchV13dynamicMemberqd__s7KeyPathCyxqd__G_tcluig")
        get { output[keyPath: keyPath] }
    }
}

extension BidirectionalCollection where SubSequence == Substring {
    // matches<R: RegexComponent>(of:) -> [Regex<R.RegexOutput>.Match]
    @_silgen_name("$sSK17_StringProcessingSs11SubSequenceRtzrlE7matches2ofSayAA5RegexV5MatchVyqd___GGqd_0__t0G6OutputQyd_0_Rsd__AA0G9ComponentRd_0_r0_lF")
    public func spotifill_matches<R: SFRegexComponent>(of r: R) -> [SFRegex<R.RegexOutput>.Match] {
        r.regex.allMatches(in: self[startIndex..<endIndex], firstOnly: false)
    }

    // contains<R: RegexComponent>(_:) -> Bool
    @_silgen_name("$sSK17_StringProcessingSs11SubSequenceRtzrlE8containsySbqd__AA14RegexComponentRd__lF")
    public func spotifill_contains<R: SFRegexComponent>(_ r: R) -> Bool {
        !r.regex.allMatches(in: self[startIndex..<endIndex], firstOnly: true).isEmpty
    }
}

extension Collection where Element: Equatable {
    // ranges<C: Collection>(of: C) -> [Range<Index>] where C.Element == Element
    @_silgen_name("$sSl17_StringProcessingSQ7ElementRpzrlE6ranges2ofSaySny5IndexQzGGqd___tSlRd__ABQyd__ACRSlF")
    public func spotifill_ranges<C: Collection>(of other: C) -> [Range<Index>] where C.Element == Element {
        let needle = Array(other)
        guard !needle.isEmpty else { return [] }
        var result: [Range<Index>] = []
        var i = startIndex
        while i != endIndex {
            var j = i, k = 0
            while k < needle.count, j != endIndex, self[j] == needle[k] { formIndex(after: &j); k += 1 }
            if k == needle.count {
                result.append(i..<j)
                i = j
            } else {
                formIndex(after: &i)
            }
        }
        return result
    }

    // split<C: Collection>(separator: C, maxSplits:omittingEmptySubsequences:) where C.Element == Element
    @_silgen_name("$sSl17_StringProcessingSQ7ElementRpzrlE5split9separator9maxSplits25omittingEmptySubsequencesSay11SubSequenceQzGqd___SiSbtSlRd__ABQyd__ACRSlF")
    public func spotifill_split<C: Collection>(separator: C, maxSplits: Int,
                                               omittingEmptySubsequences: Bool) -> [SubSequence]
        where C.Element == Element {
        let sep = Array(separator)
        guard !sep.isEmpty else { return [self[...]] }
        var result: [SubSequence] = []
        var pieceStart = startIndex, i = startIndex
        while i != endIndex, result.count < maxSplits {
            var j = i, k = 0
            while k < sep.count, j != endIndex, self[j] == sep[k] { formIndex(after: &j); k += 1 }
            if k == sep.count {
                if !(omittingEmptySubsequences && pieceStart == i) { result.append(self[pieceStart..<i]) }
                pieceStart = j
                i = j
            } else {
                formIndex(after: &i)
            }
        }
        if !(omittingEmptySubsequences && pieceStart == endIndex) { result.append(self[pieceStart..<endIndex]) }
        return result
    }
}
