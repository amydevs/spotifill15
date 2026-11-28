// SwiftUI.UIHostingConfiguration (iOS 16): SwiftUI content in UIKit cells.
//
// Spotify only uses it through init(content:), margins(_:_:), background(...),
// makeContentView() and its UIContentConfiguration conformance, so a resilient
// stand-in with its own layout works. The content view hosts the SwiftUI tree in
// a UIHostingController's view, pinned to the cell, with the configuration's
// margins (default: the cell's layout margins) applied as padding inside it so a
// background fills the whole cell like the original.

import SwiftUI
import UIKit

protocol SFHostingConfigurationErased {
    func spotifill_rootView(defaultInsets: EdgeInsets) -> AnyView
}

public struct SFHostingConfiguration<Content: View, Background: View>: UIContentConfiguration {
    var content: Content
    var background: Background
    /// Explicit margins per edge (top, leading, bottom, trailing); nil = cell layout margin.
    var margins: [CGFloat?] = [nil, nil, nil, nil]

    public func makeContentView() -> UIView & UIContentView {
        SFHostingContentView(configuration: self)
    }

    public func updated(for state: UIConfigurationState) -> SFHostingConfiguration<Content, Background> {
        self
    }
}

extension SFHostingConfiguration: SFHostingConfigurationErased {
    func spotifill_rootView(defaultInsets d: EdgeInsets) -> AnyView {
        let insets = EdgeInsets(top: margins[0] ?? d.top, leading: margins[1] ?? d.leading,
                                bottom: margins[2] ?? d.bottom, trailing: margins[3] ?? d.trailing)
        return AnyView(
            content
                .padding(insets)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(background)
        )
    }
}

/// SwiftUI._UIHostingConfigurationBackgroundView<S>: fills with a ShapeStyle.
public struct SFHostingBackgroundView<S: ShapeStyle>: View {
    var style: S
    public var body: some View { Rectangle().fill(style) }
}

final class SFHostingContentView: UIView, UIContentView {
    private let host = UIHostingController(rootView: AnyView(EmptyView()))
    private var current: UIContentConfiguration

    var configuration: UIContentConfiguration {
        get { current }
        set { current = newValue; apply() }
    }

    init(configuration: UIContentConfiguration) {
        current = configuration
        super.init(frame: .zero)
        let v = host.view!
        v.backgroundColor = .clear
        v.translatesAutoresizingMaskIntoConstraints = false
        addSubview(v)
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: topAnchor),
            v.bottomAnchor.constraint(equalTo: bottomAnchor),
            v.leadingAnchor.constraint(equalTo: leadingAnchor),
            v.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutMarginsDidChange() {
        super.layoutMarginsDidChange()
        apply()
    }

    private func apply() {
        guard let c = current as? SFHostingConfigurationErased else { return }
        let m = directionalLayoutMargins
        host.rootView = c.spotifill_rootView(
            defaultInsets: EdgeInsets(top: m.top, leading: m.leading, bottom: m.bottom, trailing: m.trailing))
        host.view.invalidateIntrinsicContentSize()
    }
}

// MARK: - Entry points (exported under SwiftUI's names)

extension SFHostingConfiguration where Background == EmptyView {
    // Exported as $s7SwiftUI22UIHostingConfigurationVA2A9EmptyViewVRs_rlE7contentACyxAEGxyXE_tcfC
    // via src/aliases.txt (@_silgen_name is ignored on initializers).
    public init(spotifill_content content: () -> Content) {
        self.init(content: content(), background: EmptyView())
    }
}

extension SFHostingConfiguration {
    // UIHostingConfiguration.margins(_: Edge.Set, _: CGFloat)
    @_silgen_name("$s7SwiftUI22UIHostingConfigurationV7marginsyACyxq_GAA4EdgeO3SetV_12CoreGraphics7CGFloatVtF")
    public func spotifill_margins(_ edges: Edge.Set, _ length: CGFloat) -> SFHostingConfiguration<Content, Background> {
        var copy = self
        if edges.contains(.top) { copy.margins[0] = length }
        if edges.contains(.leading) { copy.margins[1] = length }
        if edges.contains(.bottom) { copy.margins[2] = length }
        if edges.contains(.trailing) { copy.margins[3] = length }
        return copy
    }

    // UIHostingConfiguration.background<S: ShapeStyle>(_:)
    @_silgen_name("$s7SwiftUI22UIHostingConfigurationV10backgroundyACyxAA01_cD14BackgroundViewVyqd__GGqd__AA10ShapeStyleRd__lF")
    public func spotifill_background<S: ShapeStyle>(_ style: S) -> SFHostingConfiguration<Content, SFHostingBackgroundView<S>> {
        SFHostingConfiguration<Content, SFHostingBackgroundView<S>>(
            content: content, background: SFHostingBackgroundView(style: style), margins: margins)
    }

    // UIHostingConfiguration.background<B: View>(content:)
    @_silgen_name("$s7SwiftUI22UIHostingConfigurationV10background7contentACyxqd__Gqd__yXE_tAA4ViewRd__lF")
    public func spotifill_background<B: View>(content background: () -> B) -> SFHostingConfiguration<Content, B> {
        SFHostingConfiguration<Content, B>(content: content, background: background(), margins: margins)
    }

    // UIHostingConfiguration.makeContentView()
    @_silgen_name("$s7SwiftUI22UIHostingConfigurationV15makeContentView5UIKit09UIContentG0_So6UIViewCXcyF")
    public func spotifill_makeContentView() -> UIView & UIContentView {
        makeContentView()
    }
}
