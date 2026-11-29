// Remaining self-contained iOS 16 APIs Spotify calls unguarded.
//
// Exported under the original names with @_silgen_name, or via src/aliases.txt
// for initializers, metadata, descriptors, conformances, property descriptors
// (key paths) and async function pointers.

import Combine
import CoreGraphics
import Foundation
import StoreKit
import SwiftUI
import UIKit

// MARK: - ProposedViewSize (frozen: two optional CGFloats)

@frozen
public struct SFProposedViewSize: Equatable {
    public var width: CGFloat?
    public var height: CGFloat?

    public init(width: CGFloat?, height: CGFloat?) {
        self.width = width
        self.height = height
    }

    public static var spotifill_unspecified: SFProposedViewSize {
        @_silgen_name("$s7SwiftUI16ProposedViewSizeV11unspecifiedACvgZ")
        get { SFProposedViewSize(width: nil, height: nil) }
    }

    func replacingUnspecified(by size: CGSize) -> CGSize {
        CGSize(width: width ?? size.width, height: height ?? size.height)
    }
}

// MARK: - Font / AnyTransition

extension Font {
    // static Font.system(size:weight:design:) with optional weight/design (iOS 16)
    @_silgen_name("$s7SwiftUI4FontV6system4size6weight6designAC12CoreGraphics7CGFloatV_AC6WeightVSgAC6DesignOSgtFZ")
    public static func spotifill_system(size: CGFloat, weight: Font.Weight?, design: Font.Design?) -> Font {
        .system(size: size, weight: weight ?? .regular, design: design ?? .default)
    }
}

extension AnyTransition {
    // static AnyTransition.push(from:): slide in from `edge`, out the opposite way.
    @_silgen_name("$s7SwiftUI13AnyTransitionV4push4fromAcA4EdgeO_tFZ")
    public static func spotifill_push(from edge: Edge) -> AnyTransition {
        let opposite: Edge
        switch edge {
        case .top: opposite = .bottom
        case .bottom: opposite = .top
        case .leading: opposite = .trailing
        case .trailing: opposite = .leading
        }
        return .asymmetric(insertion: .move(edge: edge), removal: .move(edge: opposite))
            .combined(with: .opacity)
    }
}

// MARK: - ContentTransition + EnvironmentValues.contentTransition / .tint
//
// iOS 15 SwiftUI has no use for either value; they're stored so reads see writes.

public struct SFContentTransition: Equatable {
    var raw: Int  // 0 identity, 1 opacity, 2 interpolate, ...
}

extension SFContentTransition {
    public static var spotifill_opacity: SFContentTransition {
        @_silgen_name("$s7SwiftUI17ContentTransitionV7opacityACvgZ")
        get { SFContentTransition(raw: 1) }
    }
}

private struct SFContentTransitionKey: EnvironmentKey {
    static let defaultValue = SFContentTransition(raw: 0)
}

private struct SFTintKey: EnvironmentKey {
    static let defaultValue: AnyShapeStyle? = nil
}

extension EnvironmentValues {
    public var spotifill_contentTransition: SFContentTransition {
        @_silgen_name("$s7SwiftUI17EnvironmentValuesV17contentTransitionAA07ContentF0Vvg")
        get { self[SFContentTransitionKey.self] }
        @_silgen_name("$s7SwiftUI17EnvironmentValuesV17contentTransitionAA07ContentF0Vvs")
        set { self[SFContentTransitionKey.self] = newValue }
    }

    public var spotifill_tint: AnyShapeStyle? {
        @_silgen_name("$s7SwiftUI17EnvironmentValuesV4tintAA13AnyShapeStyleVSgvg")
        get { self[SFTintKey.self] }
        @_silgen_name("$s7SwiftUI17EnvironmentValuesV4tintAA13AnyShapeStyleVSgvs")
        set { self[SFTintKey.self] = newValue }
    }
}

// MARK: - SpatialTapGesture (a tap that reports where it happened)

public struct SFSpatialTapGesture: Gesture {
    public struct Value: Equatable {
        public var location: CGPoint
    }

    var count: Int
    var coordinateSpace: CoordinateSpace

    // Exported as $s7SwiftUI17SpatialTapGestureV5count15coordinateSpaceACSi_AA010CoordinateH0OtcfC
    // via src/aliases.txt (@_silgen_name is ignored on initializers).
    public init(count: Int, coordinateSpace: CoordinateSpace) {
        self.count = count
        self.coordinateSpace = coordinateSpace
    }

    public var body: _MapGesture<DragGesture, Value> {
        // A zero-distance drag ends where the finger lifts; iOS 15 has no
        // location-reporting tap gesture.
        DragGesture(minimumDistance: 0, coordinateSpace: coordinateSpace)
            .map { Value(location: $0.location) }
    }
}

extension SFSpatialTapGesture.Value {
    public var spotifill_location: CGPoint {
        @_silgen_name("$s7SwiftUI17SpatialTapGestureV5ValueV8locationSo7CGPointVvg")
        get { location }
    }
}

// MARK: - ImageRenderer

public final class SFImageRenderer<Content: View>: ObservableObject {
    public var content: Content
    public var scale: CGFloat = 1
    public var proposedSize = SFProposedViewSize(width: nil, height: nil)

    // Exported as $s7SwiftUI13ImageRendererC7contentACyxGx_tcfc via src/aliases.txt.
    // Spotify allocates the object itself and calls this initializing entry point.
    public init(content: Content) {
        self.content = content
    }

    public var spotifill_scale: CGFloat {
        get { scale }
        @_silgen_name("$s7SwiftUI13ImageRendererC5scale12CoreGraphics7CGFloatVvs")
        set { scale = newValue }
    }

    public var spotifill_proposedSize: SFProposedViewSize {
        get { proposedSize }
        @_silgen_name("$s7SwiftUI13ImageRendererC12proposedSizeAA012ProposedViewF0Vvs")
        set { proposedSize = newValue }
    }

    public var spotifill_uiImage: UIImage? {
        @_silgen_name("$s7SwiftUI13ImageRendererC02uiC0So7UIImageCSgvg")
        get { render() }
    }

    private func render() -> UIImage? {
        let host = UIHostingController(rootView: content)
        let fitting = proposedSize.replacingUnspecified(by: UIView.layoutFittingExpandedSize)
        var size = host.sizeThatFits(in: fitting)
        size.width = proposedSize.width ?? size.width
        size.height = proposedSize.height ?? size.height
        guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return nil }

        // SwiftUI only draws in a window: use a hidden, off-screen one.
        let window = UIWindow(frame: CGRect(x: -10_000, y: -10_000, width: size.width, height: size.height))
        window.rootViewController = host
        host.view.backgroundColor = .clear
        host.view.frame = CGRect(origin: .zero, size: size)
        window.isHidden = false
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        defer { window.isHidden = true }

        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
        }
    }
}

// MARK: - CGPath set operations (iOS 16): approximations

extension CGPath {
    // subtracting(_:using:): returns both paths combined; filled with the even-odd
    // rule this cuts `other` out where it lies inside `self` (the common case).
    // CGPathFillRule is an Int-backed enum passed as a small integer.
    @_silgen_name("$sSo9CGPathRefa12CoreGraphicsE11subtracting_5usingA2B_AC0A8FillRuleOtF")
    public func spotifill_subtracting(_ other: CGPath, using rule: UInt8) -> CGPath {
        let path = CGMutablePath()
        path.addPath(self)
        path.addPath(other)
        return path
    }

    // flattened(threshold:): curves are left as they are.
    @_silgen_name("$sSo9CGPathRefa12CoreGraphicsE9flattened9thresholdAbC7CGFloatV_tF")
    public func spotifill_flattened(threshold: CGFloat) -> CGPath {
        self
    }
}

// MARK: - LocalizedStringResource
//
// String.LocalizationValue is resilient (passed by address) with private storage,
// so the initializers taking one can't read its key; they produce an empty key.
// Spotify only uses them for App Intents, which don't exist on iOS 15.

public struct SFLocalizedStringResource {
    public enum BundleDescription {
        case main
        case forClass(AnyClass)
        case atURL(URL)
    }

    var key: String

    // Exported as $s10Foundation23LocalizedStringResourceV13stringLiteralACSS_tcfC via src/aliases.txt.
    public init(stringLiteral key: String) {
        self.key = key
    }

    // Exported as $s10Foundation23LocalizedStringResourceV_5table6locale6bundle7commentACSSAAE17LocalizationValueV_SSSgAA6LocaleVAC17BundleDescriptionOs06StaticC0VSgtcfC
    // via src/aliases.txt.
    public init(spotifill_value value: SFLocalizationValue, table: String?, locale: Locale,
                bundle: BundleDescription, comment: StaticString?) {
        self.key = ""
    }

    // Exported as $s10Foundation23LocalizedStringResourceV19stringInterpolationACSSAAE17LocalizationValueV0cF0V_tcfC
    // via src/aliases.txt.
    public init(spotifill_stringInterpolation value: SFLocalizationValue.StringInterpolation) {
        self.key = ""
    }
}

extension SFLocalizedStringResource {
    // Exported as $s10Foundation23LocalizedStringResourceV_12defaultValue5table6locale6bundle7commentACs06StaticC0V_SSAAE012LocalizationF0VSSSgAA6LocaleVAC17BundleDescriptionOAJSgtcfC
    // via src/aliases.txt.
    public init(spotifill_key key: StaticString, defaultValue: SFLocalizationValue, table: String?,
                locale: Locale, bundle: BundleDescription, comment: StaticString?) {
        self.key = key.description
    }
}

/// Stand-in for String.LocalizationValue (resilient: only ever passed by address).
public struct SFLocalizationValue {
    public struct StringInterpolation {}
}

// MARK: - StoreKit (not available on iOS 15)

public struct SFAppTransaction {
    public var spotifill_originalAppVersion: String {
        @_silgen_name("$s8StoreKit14AppTransactionV08originalC7VersionSSvg")
        get { "1.0" }
    }

    // static AppTransaction.shared { get async throws }
    public static var spotifill_shared: VerificationResult<SFAppTransaction> {
        get async throws { throw StoreKitError.unknown }
    }
}

public enum SFExternalLinkAccount {
    // static ExternalLinkAccount.canOpen { get async }
    public static var spotifill_canOpen: Bool {
        get async { false }
    }

    // static ExternalLinkAccount.open() async throws
    public static func spotifill_open() async throws {
        throw StoreKitError.unknown
    }
}
