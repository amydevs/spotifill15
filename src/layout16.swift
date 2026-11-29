// SwiftUI's Layout system (iOS 16) on iOS 15 SwiftUI.
//
// Field layouts follow the iOS 16 SDK interface for every type Spotify builds
// inline (@frozen): ProposedViewSize {width?, height?}, _LayoutRoot {layout},
// ViewThatFits {_tree: Tree<_SizeFittingRoot, Content>}, _SizeFittingRoot {axes},
// Grid {_tree: Tree<GridLayout, Content>}, GridLayout {alignment, hSpacing?,
// vSpacing?}, GridRow {alignment?, content}. _VariadicView.Tree is the iOS 15
// type, so these build real view trees with our roots.
//
// _LayoutRoot hosts a small layout engine: children are measured at their ideal
// size in a hidden pass (preferences), the app's Layout gets LayoutSubviews that
// answer from those measurements, and each child is drawn where placeSubviews
// put it. ViewThatFits picks the first child whose ideal size fits the screen;
// Grid is a VStack of GridRows (HStacks).
//
// Spotify's Layout conformances bind to SFLayout through the aliased protocol,
// requirement and associated-type descriptors (src/aliases.txt).

import SwiftUI
import UIKit

// MARK: - Supporting types

public struct SFViewSpacing {
    public init() {}
}

public struct SFLayoutProperties {
    public var stackOrientation: Axis?
    public init() {}
}

// MARK: - Layout protocol

public protocol SFLayout: Animatable {
    static var layoutProperties: SFLayoutProperties { get }
    associatedtype Cache = Void
    typealias Subviews = SFLayoutSubviews
    func makeCache(subviews: SFLayoutSubviews) -> Cache
    func updateCache(_ cache: inout Cache, subviews: SFLayoutSubviews)
    func spacing(subviews: SFLayoutSubviews, cache: inout Cache) -> SFViewSpacing
    func sizeThatFits(proposal: SFProposedViewSize, subviews: SFLayoutSubviews, cache: inout Cache) -> CGSize
    func placeSubviews(in bounds: CGRect, proposal: SFProposedViewSize, subviews: SFLayoutSubviews, cache: inout Cache)
    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: SFProposedViewSize,
                           subviews: SFLayoutSubviews, cache: inout Cache) -> CGFloat?
    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: SFProposedViewSize,
                           subviews: SFLayoutSubviews, cache: inout Cache) -> CGFloat?
}

extension SFLayout {
    public static var layoutProperties: SFLayoutProperties { SFLayoutProperties() }
    public func updateCache(_ cache: inout Cache, subviews: SFLayoutSubviews) {}
    public func spacing(subviews: SFLayoutSubviews, cache: inout Cache) -> SFViewSpacing { SFViewSpacing() }
    public func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: SFProposedViewSize,
                                  subviews: SFLayoutSubviews, cache: inout Cache) -> CGFloat? { nil }
    public func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: SFProposedViewSize,
                                  subviews: SFLayoutSubviews, cache: inout Cache) -> CGFloat? { nil }
}

extension SFLayout where Cache == () {
    public func makeCache(subviews: SFLayoutSubviews) -> Cache { () }
}

// MARK: - LayoutValueKey / _LayoutTrait / View.layoutValue

public protocol SFLayoutValueKey {
    associatedtype Value
    static var defaultValue: Value { get }
}

public struct SFLayoutTrait<K: SFLayoutValueKey>: _ViewTraitKey {
    public static var defaultValue: K.Value { K.defaultValue }
}

extension View {
    @_silgen_name("$s7SwiftUI4ViewPAAE11layoutValue3key5valueQrqd__m_0E0Qyd__tAA06LayoutE3KeyRd__lF")
    public func spotifill_layoutValue<K: SFLayoutValueKey>(key: K.Type, value: K.Value) -> some View {
        _trait(SFLayoutTrait<K>.self, value)
    }
}

// MARK: - LayoutSubviews / LayoutSubview

final class SFLayoutEngine {
    let children: _VariadicView.Children
    let sizes: [CGSize]
    var placements: [Int: (position: CGPoint, anchor: UnitPoint, proposal: SFProposedViewSize)] = [:]

    init(children: _VariadicView.Children, sizes: [CGSize]) {
        self.children = children
        self.sizes = sizes
    }

    func size(of index: Int, for proposal: SFProposedViewSize) -> CGSize {
        let ideal = index < sizes.count ? sizes[index] : .zero
        func clamp(_ ideal: CGFloat, _ proposed: CGFloat?) -> CGFloat {
            guard let proposed, proposed.isFinite else { return ideal }
            return min(ideal, max(0, proposed))
        }
        return CGSize(width: clamp(ideal.width, proposal.width), height: clamp(ideal.height, proposal.height))
    }

    func frame(of index: Int) -> CGRect {
        guard let p = placements[index] else {
            return CGRect(origin: .zero, size: size(of: index, for: SFProposedViewSize(width: nil, height: nil)))
        }
        let s = size(of: index, for: p.proposal)
        return CGRect(x: p.position.x - p.anchor.x * s.width, y: p.position.y - p.anchor.y * s.height,
                      width: s.width, height: s.height)
    }

    func trait<K: SFLayoutValueKey>(_ key: K.Type, of index: Int) -> K.Value {
        guard index < children.count else { return K.defaultValue }
        return children[children.index(children.startIndex, offsetBy: index)][SFLayoutTrait<K>.self]
    }
}

public struct SFLayoutSubview: Equatable {
    let index: Int
    let engine: SFLayoutEngine

    public static func == (a: SFLayoutSubview, b: SFLayoutSubview) -> Bool {
        a.index == b.index && a.engine === b.engine
    }

    public var priority: Double { 0 }
    public var spacing: SFViewSpacing { SFViewSpacing() }
}

extension SFLayoutSubview {
    // LayoutSubview.sizeThatFits(_:)
    @_silgen_name("$s7SwiftUI13LayoutSubviewV12sizeThatFitsySo6CGSizeVAA16ProposedViewSizeVF")
    public func spotifill_sizeThatFits(_ proposal: SFProposedViewSize) -> CGSize {
        engine.size(of: index, for: proposal)
    }

    // LayoutSubview.place(at:anchor:proposal:)
    @_silgen_name("$s7SwiftUI13LayoutSubviewV5place2at6anchor8proposalySo7CGPointV_AA9UnitPointVAA16ProposedViewSizeVtF")
    public func spotifill_place(at position: CGPoint, anchor: UnitPoint, proposal: SFProposedViewSize) {
        engine.placements[index] = (position, anchor, proposal)
    }

    // LayoutSubview[key:] for LayoutValueKey
    public subscript<K: SFLayoutValueKey>(spotifill_key key: K.Type) -> K.Value {
        @_silgen_name("$s7SwiftUI13LayoutSubviewVy5ValueQzxmcAA0cE3KeyRzluig")
        get { engine.trait(key, of: index) }
    }
}

public struct SFLayoutSubviews: Equatable, RandomAccessCollection {
    public typealias Element = SFLayoutSubview
    public typealias Index = Int
    public typealias SubSequence = SFLayoutSubviews
    public typealias Indices = Range<Int>

    let engine: SFLayoutEngine
    let range: Range<Int>
    public var layoutDirection: LayoutDirection = .leftToRight

    init(engine: SFLayoutEngine, range: Range<Int>) {
        self.engine = engine
        self.range = range
    }

    public var startIndex: Int { range.lowerBound }
    public var endIndex: Int { range.upperBound }
    public var indices: Range<Int> { range }
    public subscript(index: Int) -> SFLayoutSubview { SFLayoutSubview(index: index, engine: engine) }
    public subscript(bounds: Range<Int>) -> SFLayoutSubviews { SFLayoutSubviews(engine: engine, range: bounds) }

    public static func == (a: SFLayoutSubviews, b: SFLayoutSubviews) -> Bool {
        a.engine === b.engine && a.range == b.range
    }
}

extension SFLayoutSubviews {
    // LayoutSubviews[Int]
    public subscript(spotifill_index index: Int) -> SFLayoutSubview {
        @_silgen_name("$s7SwiftUI14LayoutSubviewsVyAA0C7SubviewVSicig")
        get { self[index] }
    }
}

// MARK: - _LayoutRoot + layout engine host

private struct SFChildSizesKey: PreferenceKey {
    static var defaultValue: [Int: CGSize] = [:]
    static func reduce(value: inout [Int: CGSize], nextValue: () -> [Int: CGSize]) {
        value.merge(nextValue()) { $1 }
    }
}

private struct SFAvailableWidthKey: PreferenceKey {
    static var defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) { value = nextValue() ?? value }
}

/// Measures each child at its ideal size (hidden), reporting sizes by index.
private struct SFMeasureChildren: View {
    let children: _VariadicView.Children

    var body: some View {
        ZStack {
            ForEach(Array(zip(children.indices, children)), id: \.1.id) { index, child in
                child.fixedSize().background(GeometryReader { g in
                    Color.clear.preference(key: SFChildSizesKey.self, value: [index: g.size])
                })
            }
        }
        .hidden()
        .allowsHitTesting(false)
    }
}

struct SFLayoutHost<L: SFLayout>: View {
    let layout: L
    let children: _VariadicView.Children
    @State private var sizes: [Int: CGSize] = [:]
    @State private var width: CGFloat?

    var body: some View {
        let count = children.count
        let engine = SFLayoutEngine(children: children,
                                    sizes: (0..<count).map { sizes[$0] ?? .zero })
        let subviews = SFLayoutSubviews(engine: engine, range: 0..<count)
        let proposal = SFProposedViewSize(width: width, height: nil)
        var cache = layout.makeCache(subviews: subviews)
        var size = layout.sizeThatFits(proposal: proposal, subviews: subviews, cache: &cache)
        if !size.width.isFinite { size.width = width ?? 0 }
        if !size.height.isFinite { size.height = 0 }
        layout.placeSubviews(in: CGRect(origin: .zero, size: size), proposal: proposal, subviews: subviews, cache: &cache)

        return VStack(spacing: 0) {
            // Zero-height probe for the width this container is offered.
            Color.clear.frame(height: 0).frame(maxWidth: .infinity)
                .background(GeometryReader { g in
                    Color.clear.preference(key: SFAvailableWidthKey.self, value: g.size.width)
                })
            ZStack(alignment: .topLeading) {
                ForEach(Array(zip(children.indices, children)), id: \.1.id) { index, child in
                    let f = engine.frame(of: index)
                    child.frame(width: f.width, height: f.height).offset(x: f.minX, y: f.minY)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        }
        .background(SFMeasureChildren(children: children))
        .onPreferenceChange(SFChildSizesKey.self) { sizes = $0 }
        .onPreferenceChange(SFAvailableWidthKey.self) { width = $0 }
    }
}

@frozen
public struct SFLayoutRoot<L: SFLayout>: _VariadicView_UnaryViewRoot {
    @usableFromInline
    var layout: L

    // Exported as $s7SwiftUI11_LayoutRootVyACyxGxcfC via src/aliases.txt.
    public init(_ layout: L) {
        self.layout = layout
    }

    public func body(children: _VariadicView.Children) -> some View {
        SFLayoutHost(layout: layout, children: children)
    }
}

// MARK: - ViewThatFits

struct SFViewThatFitsHost: View {
    let axes: Axis.Set
    let children: _VariadicView.Children
    @State private var sizes: [Int: CGSize] = [:]

    var body: some View {
        let limit = CGSize(width: UIScreen.main.bounds.width - 32, height: UIScreen.main.bounds.height)
        let count = children.count
        let chosen = (0..<count).first { i in
            guard let s = sizes[i] else { return false }
            return (!axes.contains(.horizontal) || s.width <= limit.width + 0.5) &&
                (!axes.contains(.vertical) || s.height <= limit.height + 0.5)
        } ?? max(0, count - 1)
        return ZStack {
            ForEach(Array(zip(children.indices, children)), id: \.1.id) { index, child in
                if index == chosen { child }
            }
        }
        .background(SFMeasureChildren(children: children))
        .onPreferenceChange(SFChildSizesKey.self) { sizes = $0 }
    }
}

@frozen
public struct SFSizeFittingRoot: _VariadicView_UnaryViewRoot {
    @usableFromInline
    var axes: Axis.Set

    init(axes: Axis.Set) { self.axes = axes }

    public func body(children: _VariadicView.Children) -> some View {
        SFViewThatFitsHost(axes: axes, children: children)
    }
}

@frozen
public struct SFViewThatFits<Content: View>: View {
    @usableFromInline
    var _tree: _VariadicView.Tree<SFSizeFittingRoot, Content>

    public var body: some View { _tree }

    // Exported as $s7SwiftUI12ViewThatFitsV2in7contentACyxGAA4AxisO3SetV_xyXEtcfC via src/aliases.txt.
    public init(in axes: Axis.Set, content: () -> Content) {
        _tree = _VariadicView.Tree(SFSizeFittingRoot(axes: axes)) { content() }
    }
}

// MARK: - Grid / GridRow
//
// Rows are HStacks of cells. Each cell reports its ideal width per column; the
// grid keeps the widest per column and gives every cell in that column that
// width (aligned by the grid's alignment), so columns line up across rows.

private struct SFGridHorizontalSpacingKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

private struct SFGridColumnWidthsKey: EnvironmentKey {
    static let defaultValue: [Int: CGFloat] = [:]
}

private struct SFGridCellAlignmentKey: EnvironmentKey {
    static let defaultValue: HorizontalAlignment = .center
}

private struct SFGridColumnWidthsPreference: PreferenceKey {
    static var defaultValue: [Int: CGFloat] = [:]
    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) {
        value.merge(nextValue()) { max($0, $1) }
    }
}

extension EnvironmentValues {
    var sfGridHorizontalSpacing: CGFloat? {
        get { self[SFGridHorizontalSpacingKey.self] }
        set { self[SFGridHorizontalSpacingKey.self] = newValue }
    }

    fileprivate var sfGridColumnWidths: [Int: CGFloat] {
        get { self[SFGridColumnWidthsKey.self] }
        set { self[SFGridColumnWidthsKey.self] = newValue }
    }

    fileprivate var sfGridCellAlignment: HorizontalAlignment {
        get { self[SFGridCellAlignmentKey.self] }
        set { self[SFGridCellAlignmentKey.self] = newValue }
    }
}

struct SFGridHost: View {
    let layout: SFGridLayout
    let children: _VariadicView.Children
    @State private var widths: [Int: CGFloat] = [:]

    var body: some View {
        VStack(alignment: layout.alignment.horizontal, spacing: layout.verticalSpacing) {
            ForEach(children) { $0 }
        }
        .environment(\.sfGridHorizontalSpacing, layout.horizontalSpacing)
        .environment(\.sfGridColumnWidths, widths)
        .environment(\.sfGridCellAlignment, layout.alignment.horizontal)
        .onPreferenceChange(SFGridColumnWidthsPreference.self) { widths = $0 }
    }
}

@frozen
public struct SFGridLayout: _VariadicView_UnaryViewRoot {
    public var alignment: Alignment
    public var horizontalSpacing: CGFloat?
    public var verticalSpacing: CGFloat?

    public func body(children: _VariadicView.Children) -> some View {
        SFGridHost(layout: self, children: children)
    }
}

@frozen
public struct SFGrid<Content: View>: View {
    @usableFromInline
    var _tree: _VariadicView.Tree<SFGridLayout, Content>

    public var body: some View { _tree }
}

struct SFGridRowCells: View {
    let alignment: VerticalAlignment?
    let children: _VariadicView.Children
    @Environment(\.sfGridHorizontalSpacing) private var spacing
    @Environment(\.sfGridColumnWidths) private var widths
    @Environment(\.sfGridCellAlignment) private var cellAlignment

    var body: some View {
        HStack(alignment: alignment ?? .center, spacing: spacing) {
            ForEach(Array(zip(children.indices, children)), id: \.1.id) { column, cell in
                cell
                    .fixedSize(horizontal: true, vertical: false)
                    .background(GeometryReader { g in
                        Color.clear.preference(key: SFGridColumnWidthsPreference.self, value: [column: g.size.width])
                    })
                    .frame(width: widths[column], alignment: Alignment(horizontal: cellAlignment, vertical: .center))
            }
        }
    }
}

struct SFGridRowRoot: _VariadicView_UnaryViewRoot {
    let alignment: VerticalAlignment?

    func body(children: _VariadicView.Children) -> some View {
        SFGridRowCells(alignment: alignment, children: children)
    }
}

@frozen
public struct SFGridRow<Content: View>: View {
    @usableFromInline
    var alignment: VerticalAlignment?
    @usableFromInline
    var content: Content

    public var body: some View {
        _VariadicView.Tree(SFGridRowRoot(alignment: alignment)) { content }
    }
}
