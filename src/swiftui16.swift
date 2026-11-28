// SwiftUI 4 (iOS 16) types reimplemented on iOS 15 SwiftUI.

import SwiftUI

/// SwiftUI.AnyShape: a type-erased Shape.
public struct SFAnyShape: Shape {
    let makePath: (CGRect) -> Path

    public init<S: Shape>(_ shape: S) {
        makePath = { shape.path(in: $0) }
    }

    public func path(in rect: CGRect) -> Path {
        makePath(rect)
    }
}

extension SFAnyShape {
    // AnyShape.init<S: Shape>(_:)
    // Exported as $s7SwiftUI8AnyShapeVyACxcAA0D0RzlufC via src/aliases.txt
    // (@_silgen_name is ignored on initializers).
    public init<S: Shape>(spotifill shape: S) {
        self.init(shape)
    }
}
