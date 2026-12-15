import Foundation
import XShader

/// Ambient state threaded through both layout passes. Currently just the
/// environment (so `Text` can reach the text measurer); a natural home for a
/// layout-direction flip or a debug flag later.
struct LayoutContext {
    var environment: EnvironmentValues
    /// Canvas size used by `Length.fraction(..., coordinateSpace: .global)`.
    var referenceSize: Size = .zero
    /// Which layout pass this is. A node remembers the sizes it measured only
    /// for the pass that measured them (see `LayoutNode.measure`).
    var pass: UInt64 = 0
    /// Stable across passes with the same canvas measurement metrics.
    var measurementRevision: UInt64?
    /// Changes with whatever a kept subtree may read besides its own revision and state (see `LayoutHost.keepRevision`).
    var keepRevision: UInt64? = 0
    /// Shared by the measure and place walks so stacks can reuse their
    /// flexibility ordering within this pass.
    var stackOrderCache = StackOrderCache()
}

final class StackOrderCache {
    private struct Key: Hashable {
        var axis: Axis
        var children: [ObjectIdentifier]
    }

    private var orders: [Key: [Int]] = [:]

    func order(axis: Axis, children: [LayoutNode], compute: () -> [Int]) -> [Int] {
        let key = Key(axis: axis, children: children.map(ObjectIdentifier.init))
        if let order = orders[key] { return order }
        let order = compute()
        orders[key] = order
        return order
    }
}

/// Hands out a fresh pass number per `LayoutHost` walk. Layout is single
/// threaded, one pass at a time.
enum LayoutPass {
    nonisolated(unsafe) private static var last: UInt64 = 0
    static func next() -> UInt64 {
        last &+= 1
        return last
    }
}

/// A resolved node in the layout tree. One is created per primitive during
/// lowering; composites contribute none of their own (they expand to their
/// `body`'s nodes). Reference type so the two-pass engine can write `frame`
/// back in place.
final class LayoutNode {
    /// How this node measures itself and positions its children.
    var layout: any NodeLayout {
        didSet { forgetSizes() }
    }
    /// Direct children, already lowered.
    var children: [LayoutNode] {
        didSet { forgetSizes() }
    }
    /// Filled by the place pass, in absolute canvas coordinates.
    var frame: Rect = .zero

    /// Draw callback for leaves that paint (`Color`, `Text`, `DrawLayer`).
    var draw: ((Rect, RenderContext) -> Void)? {
        didSet { staticDrawingCache = nil }
    }
    var drawIsStatic = false
    /// Nothing but a frame, children and perhaps a drawing: none of what follows was ever set. Painting walks past such a
    /// node without looking at each.
    private(set) var plain = true
    /// The subtree's painting is kept on this node while it stands as placed (a retained layout's root).
    var keepsPainting = false
    var paintRecord: PaintRecord?
    var staticDrawingCache: AnyObject?
    /// Named-rect export set by `.anchor(_:)`.
    var anchor: AnchorID? { didSet { plain = false } }
    /// Hit-region payload set by `.region(_:)` / `.onTapGesture(_:)`.
    var region: AnyHashable? { didSet { plain = false } }
    /// Semantic action target set by `.control(_:)`.
    var control: XControl? { didSet { plain = false } }
    /// Tap action set by `.onTapGesture { ... }`.
    var tapGesture: (() -> Void)? { didSet { plain = false } }
    var tapGestureID: String? { didSet { plain = false } }
    var tapGestureLabel: String? { didSet { plain = false } }
    /// The help tag `.toolTip(_:)` attaches to this frame; the host draws it by the pointer after a short rest.
    var toolTip: String? { didSet { plain = false } }
    /// What a press does here while Option is held (`.optionHint(_:)`): shown by the pointer as soon as Option is down.
    var optionHint: String? { didSet { plain = false } }
    /// Drag gesture registered by `.gesture(DragGesture(...))`.
    var dragGesture: DragGesture? { didSet { plain = false } }
    /// Wheel and trackpad scrolling of this node (a scroll view's or a lazy grid's), along `axis`.
    var scrollRegion: (axis: Axis, action: @Sendable (Double) -> Void)? { didSet { plain = false } }
    /// Long-press gesture registered by `.gesture(LongPressGesture(...))`.
    var longPressGesture: LongPressGesture? { didSet { plain = false } }
    /// Press gesture registered by `.gesture(PressGesture())`.
    var pressGesture: PressGesture? { didSet { plain = false } }
    /// Registered by `.draggable`, `.dropDestination` and `.contextMenu`.
    var dragSource: DragSourceSpec? { didSet { plain = false } }
    var dropTarget: DropTargetSpec? { didSet { plain = false } }
    var contextMenu: ContextMenuSpec? { didSet { plain = false } }
    /// Registered by `.keyboardShortcut`.
    var shortcut: ShortcutSpec? { didSet { plain = false } }
    /// Register `tapGesture` after the children so anything inside wins the
    /// first-match hit test (a scrim behind a sheet's content).
    var tapGestureAfterChildren = false { didSet { plain = false } }
    /// This subtree paints but contributes no regions, controls or taps (the
    /// screen behind a presented sheet).
    var blocksInput = false { didSet { plain = false } }
    /// This node is painted over its siblings and takes the pointer before them (a pinned row over the rows under it).
    /// The parent says `floorsLiftedInput`.
    var liftsInput = false { didSet { plain = false } }
    var floorsLiftedInput = false { didSet { plain = false } }
    /// Set by `.midiLearnTarget`: in learn mode an overlay takes this node's place for the pointer.
    var midiLearn: MIDILearnTarget? { didSet { plain = false } }
    /// Set by `.midiLearnPassthrough`: this subtree keeps its input while learn mode is on.
    var midiLearnPassthrough = false { didSet { plain = false } }
    /// Every control in this subtree reports this focus scope.
    var focusScopeOverride: FocusScopeID? { didSet { plain = false } }
    /// `Spacer` marker. A stack treats such a child as flexible on its own main
    /// axis (`[spacerMinLength, ∞]`) and zero on the cross axis.
    var isSpacer = false
    var spacerMinLength: Double = 0
    /// Render-only transform scoped to this node's subtree (`.transform(_:)`).
    var transform: XTransform? { didSet { plain = false } }
    /// Render-only transform that depends on this node's resolved frame
    /// (`.rotationEffect(_, anchor:)`, `.scaleEffect(anchor:)`).
    var transformInFrame: ((Rect) -> XTransform)? { didSet { plain = false } }
    /// Shader applied to this node's rendered subtree. Like transforms, this
    /// never affects measurement or placement.
    var shader: AnyShader? { didSet { plain = false } }
    /// Render-only clipping scoped to this node's resolved frame.
    var clipsToBounds = false { didSet { plain = false } }
    /// Updates this viewport's stored offset after directional focus navigation.
    var scrollFocusOffset: (@Sendable (Double) -> Void)? { didSet { plain = false } }
    /// Content that can only be built once the node's resolved frame is known
    /// (`GeometryReader`). The engine runs this during `place`.
    var lazyChildren: (@XUIActor (Rect, LayoutContext) async -> [LayoutNode])?
    /// The lazy callback supplies a subtree with its absolute frames resolved.
    var lazyChildrenArePlaced = false

    private var measuredSizes: [ProposedSize: Size] = [:]
    private var measuredPass: UInt64 = .max

    private func forgetSizes() {
        if !measuredSizes.isEmpty { measuredSizes.removeAll(keepingCapacity: true) }
    }

    /// `layout.sizeThatFits`, remembered per proposal for the rest of the pass.
    /// A stack asks each child for its size several times (flexibility probes at
    /// 0 and ∞, then the share it hands out, then again to place), and every
    /// child does the same to its own children, so without this the number of
    /// measurements multiplies with each level of nesting. `NodeLayout` is
    /// documented as pure, so the answer cannot change within a pass.
    func measure(_ proposal: ProposedSize, _ context: LayoutContext) -> Size {
        if measuredPass != context.pass {
            measuredSizes.removeAll(keepingCapacity: true)
            measuredPass = context.pass
        }
        let profiling = XViewProfiler.isEnabled
        let layoutType = profiling ? String(reflecting: type(of: layout)) : ""
        if let known = measuredSizes[proposal] {
            if profiling { XViewProfiler.recordCount("measure_hit", type: layoutType) }
            return known
        }
        let start = XViewProfiler.beginMeasure(type: layoutType)
        let size = layout.sizeThatFits(proposal, children, context)
        XViewProfiler.endMeasure(startedAt: start)
        measuredSizes[proposal] = size
        return size
    }

    init(layout: any NodeLayout, children: [LayoutNode] = []) {
        self.layout = layout
        self.children = children
    }
}

/// The measure/place contract. Implementations must be pure functions of their
/// inputs — the engine may call `sizeThatFits` several times per node.
protocol NodeLayout {
    /// Return the size this node wants, given what the parent offers.
    func sizeThatFits(_ proposal: ProposedSize, _ children: [LayoutNode], _ context: LayoutContext) -> Size
    /// Set `child.frame` (absolute) for every direct child. Do **not** recurse —
    /// the engine walks grandchildren.
    func placeChildren(in rect: Rect, _ children: [LayoutNode], _ context: LayoutContext)
}

extension NodeLayout {
    func placeChildren(in rect: Rect, _ children: [LayoutNode], _ context: LayoutContext) {
        // Default: hand the whole rect to each child (ZStack-style overlay).
        for child in children {
            let size = child.measure(ProposedSize(rect.size), context)
            child.frame = Alignment.center.position(size, in: rect)
        }
    }
}
