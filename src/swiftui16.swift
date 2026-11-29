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

// MARK: - _GeometryActionModifier (backs View.onGeometryChange(for:of:action:))
//
// Spotify writes this struct inline as two closures (verified in
// VisibilityTracker.body: transform at +0x0, action at +0x10, both at maximal
// abstraction), or builds it with init(value:action:). On iOS 15 the geometry is
// observed with a GeometryReader in the background.

public struct SFGeometryActionModifier<Value: Equatable>: ViewModifier {
    public var value: (GeometryProxy) -> Value
    public var action: (Value) -> Void

    // Exported as $s7SwiftUI23_GeometryActionModifierV5value6actionACyxGxAA0C5ProxyVc_yxctcfC
    // via src/aliases.txt (@_silgen_name is ignored on initializers).
    public init(value: @escaping (GeometryProxy) -> Value, action: @escaping (Value) -> Void) {
        self.value = value
        self.action = action
    }

    public func body(content: Content) -> some View {
        content.background(
            GeometryReader { proxy in
                SFGeometryActionProbe(value: value(proxy), action: action)
            }
        )
    }
}

struct SFGeometryActionProbe<Value: Equatable>: View {
    let value: Value
    let action: (Value) -> Void

    var body: some View {
        Color.clear
            .onAppear { action(value) }
            .onChange(of: value) { action($0) }
    }
}

// MARK: - UnevenRoundedRectangle / RectangleCornerRadii
//
// RectangleCornerRadii is returned in d0-d3 (frozen, four CGFloats). Spotify sets
// UnevenRoundedRectangle's fields through its metadata (radii at offset 0, style
// via the enum's value witnesses), so a resilient stand-in with the same fields works.

@frozen
public struct SFRectangleCornerRadii: Equatable {
    public var topLeading: CGFloat
    public var bottomLeading: CGFloat
    public var bottomTrailing: CGFloat
    public var topTrailing: CGFloat

    // Exported as $s7SwiftUI20RectangleCornerRadiiV7topLeft0F5Right06bottomH00iG0AC12CoreGraphics7CGFloatV_A3JtcfC
    // via src/aliases.txt (@_silgen_name is ignored on initializers).
    public init(topLeft: CGFloat, topRight: CGFloat, bottomRight: CGFloat, bottomLeft: CGFloat) {
        topLeading = topLeft
        bottomLeading = bottomLeft
        bottomTrailing = bottomRight
        topTrailing = topRight
    }
}

public struct SFUnevenRoundedRectangle: Shape {
    public var cornerRadii: SFRectangleCornerRadii
    public var style: RoundedCornerStyle

    public func path(in rect: CGRect) -> Path {
        let limit = min(rect.width, rect.height) / 2
        func r(_ v: CGFloat) -> CGFloat { max(0, min(v, limit)) }
        let tl = r(cornerRadii.topLeading), tr = r(cornerRadii.topTrailing)
        let br = r(cornerRadii.bottomTrailing), bl = r(cornerRadii.bottomLeading)
        var p = Path()
        p.move(to: CGPoint(x: rect.minX + tl, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY))
        p.addArc(center: CGPoint(x: rect.maxX - tr, y: rect.minY + tr), radius: tr,
                 startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - br))
        p.addArc(center: CGPoint(x: rect.maxX - br, y: rect.maxY - br), radius: br,
                 startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        p.addLine(to: CGPoint(x: rect.minX + bl, y: rect.maxY))
        p.addArc(center: CGPoint(x: rect.minX + bl, y: rect.maxY - bl), radius: bl,
                 startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + tl))
        p.addArc(center: CGPoint(x: rect.minX + tl, y: rect.minY + tl), radius: tl,
                 startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        p.closeSubpath()
        return p
    }
}

// MARK: - Scroll modifiers (iOS 16), applied to the enclosing UIScrollView
//
// iOS 15 SwiftUI has no API for these, but a SwiftUI ScrollView is a UIScrollView:
// a zero-size probe view finds the nearest one (an ancestor, or the scroll view
// beside it when the modifier is on the ScrollView itself) and sets the property.

final class SFScrollViewProbe: UIView {
    var apply: (UIScrollView) -> Void = { _ in }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        DispatchQueue.main.async { [weak self] in self?.applyToScrollView() }
    }

    private func applyToScrollView() {
        guard window != nil else { return }
        var view: UIView? = superview
        var depth = 0
        while let v = view, depth < 12 {
            if let scroll = v as? UIScrollView {
                apply(scroll)
                return
            }
            if let scroll = Self.firstScrollView(in: v, around: convert(bounds, to: v), depth: 3) {
                apply(scroll)
                return
            }
            view = v.superview
            depth += 1
        }
    }

    private static func firstScrollView(in view: UIView, around rect: CGRect, depth: Int) -> UIScrollView? {
        guard depth > 0 else { return nil }
        for sub in view.subviews {
            if let scroll = sub as? UIScrollView, scroll.frame.insetBy(dx: -1, dy: -1).intersects(rect) {
                return scroll
            }
            if let found = firstScrollView(in: sub, around: sub.convert(rect, from: view), depth: depth - 1) {
                return found
            }
        }
        return nil
    }
}

struct SFScrollViewTweak: UIViewRepresentable {
    let apply: (UIScrollView) -> Void

    func makeUIView(context: Context) -> SFScrollViewProbe {
        let v = SFScrollViewProbe()
        v.isUserInteractionEnabled = false
        v.apply = apply
        return v
    }

    func updateUIView(_ view: SFScrollViewProbe, context: Context) {
        view.apply = apply
    }
}

public struct SFScrollIndicatorVisibility {
    var raw: Int  // 0 automatic, 1 visible, 2 hidden, 3 never
}

public struct SFScrollDismissesKeyboardMode {
    var raw: Int  // 0 automatic, 1 immediately, 2 interactively, 3 never
}

extension SFScrollIndicatorVisibility {
    public static var spotifill_hidden: SFScrollIndicatorVisibility {
        @_silgen_name("$s7SwiftUI25ScrollIndicatorVisibilityV6hiddenACvgZ")
        get { SFScrollIndicatorVisibility(raw: 2) }
    }
}

extension SFScrollDismissesKeyboardMode {
    public static var spotifill_interactively: SFScrollDismissesKeyboardMode {
        @_silgen_name("$s7SwiftUI27ScrollDismissesKeyboardModeV13interactivelyACvgZ")
        get { SFScrollDismissesKeyboardMode(raw: 2) }
    }
}

// MARK: - iOS 16 View modifiers returning `some View`
//
// Besides the functions, Spotify's view types name these opaque return types, so
// each function's opaque type descriptor is aliased to the original in aliases.txt.

extension View {
    @_silgen_name("$s7SwiftUI4ViewPAAE9underline_7pattern5colorQrSb_AA4TextV9LineStyleV7PatternVAA5ColorVSgtF")
    public func spotifill_underline(_ isActive: Bool, pattern: Text.LineStyle.Pattern, color: Color?) -> some View {
        self  // only Text can be underlined on iOS 15
    }

    @_silgen_name("$s7SwiftUI4ViewPAAE9lineLimit_13reservesSpaceQrSi_SbtF")
    public func spotifill_lineLimit(_ limit: Int, reservesSpace: Bool) -> some View {
        lineLimit(limit)
    }

    @_silgen_name("$s7SwiftUI4ViewPAAE16scrollIndicators_4axesQrAA25ScrollIndicatorVisibilityV_AA4AxisO3SetVtF")
    public func spotifill_scrollIndicators(_ visibility: SFScrollIndicatorVisibility, axes: Axis.Set) -> some View {
        // 2 hidden, 3 never: hide; 0 automatic / 1 visible: show
        let show = visibility.raw < 2
        return background(SFScrollViewTweak { scroll in
            if axes.contains(.vertical) { scroll.showsVerticalScrollIndicator = show }
            if axes.contains(.horizontal) { scroll.showsHorizontalScrollIndicator = show }
        }.frame(width: 0, height: 0))
    }

    @_silgen_name("$s7SwiftUI4ViewPAAE23scrollDismissesKeyboardyQrAA06ScrolleF4ModeVF")
    public func spotifill_scrollDismissesKeyboard(_ mode: SFScrollDismissesKeyboardMode) -> some View {
        // 0 automatic, 1 immediately, 2 interactively, 3 never
        background(SFScrollViewTweak { scroll in
            switch mode.raw {
            case 1: scroll.keyboardDismissMode = .onDrag
            case 2: scroll.keyboardDismissMode = .interactive
            case 3: scroll.keyboardDismissMode = .none
            default: break
            }
        }.frame(width: 0, height: 0))
    }
}

// MARK: - _OverlayPreferenceModifier / _BackgroundPreferenceModifier (iOS 16)
//
// Behind overlayPreferenceValue(_:alignment:_:) / backgroundPreferenceValue(...).
// @frozen {transform, alignment} like the originals (Spotify builds them inline);
// iOS 15's overlayPreferenceValue(_:_:) has no alignment, so it's applied with a
// full-size frame.

@frozen
public struct SFOverlayPreferenceModifier<Key: PreferenceKey, Overlay: View>: ViewModifier {
    public var transform: (Key.Value) -> Overlay
    public var alignment: Alignment

    public func body(content: Content) -> some View {
        content.overlayPreferenceValue(Key.self) { value in
            transform(value).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
        }
    }
}

@frozen
public struct SFBackgroundPreferenceModifier<Key: PreferenceKey, Overlay: View>: ViewModifier {
    public var transform: (Key.Value) -> Overlay
    public var alignment: Alignment

    public func body(content: Content) -> some View {
        content.backgroundPreferenceValue(Key.self) { value in
            transform(value).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
        }
    }
}
