// Test fixture: an iOS 16.1 app using the Swift 5.7 features Spotify needs
// spotifill for. tests/test_fixture.py builds it twice: as written, and with
// every `any P<X>` turned into plain `any P` (what the patcher must produce).
// Field types are what get compared, so cover the mangling cases that matter:
// substitution references before/after the existential, identifiers with word
// substitutions, generic parameters, function types and nesting.

public protocol P<A> { associatedtype A }
public struct Box: P { public typealias A = Int; public init() {} }
public struct FailureFailure: Error { public init() {} }

public struct Fields {
    public var plain: any P<Int>
    public var opt: (any P<Int>)?
    public var tuple: ((any P<Int>)?, (any P<Int>)?)
    public var mixed: ((any P<Int>)?, Box?, (any P<Box>)?, Box?)
    public var meta: (any P<Int>).Type
    public var dict: [String: any P<Int>]
    public var nested: [String: [(any P<Box>)?]]
    public var result: Result<(any P<Int>)?, FailureFailure>
    public var fn: ((any P<Int>)?) -> (any P<Int>)?
    public var words: (FailureFailure?, (any P<Int>)?, FailureFailure?)
}

public struct Generic<T> {
    public var t: T
    public var e: (any P<T>)?
    public var pair: ((any P<T>)?, T?, (any P<T>)?)
}

@inline(never) func typeName<T>(_: T.Type) -> String { "\(T.self)" }

@main struct App {
    static func main() {
        let xs: [any P<Int>] = [Box()]
        print(typeName([(any P<Int>)?].self), xs.count, ContinuousClock().now)
        if let b = (Box() as Any) as? any P<Int> { print(b) }
    }
}
