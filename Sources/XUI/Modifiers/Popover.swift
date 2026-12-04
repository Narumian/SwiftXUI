import Foundation

/// Places a popover's panel by the frame of an anchor in the base it is over: under it and flush with its leading edge,
/// kept inside the base's area (over the anchor instead when there is no room under it).
///
/// The base is placed before this layer (it is the earlier child), so its frames are final when this runs.
struct PopoverLayout: NodeLayout {
    let anchor: AnchorID
    let base: LayoutNode
    let gap: Double

    func sizeThatFits(_ proposal: ProposedSize, _ children: [LayoutNode], _ context: LayoutContext) -> Size {
        proposal.resolved(fallback: Size(width: 10, height: 10))
    }

    func placeChildren(in rect: Rect, _ children: [LayoutNode], _ context: LayoutContext) {
        let target = Self.frame(of: anchor, in: base)
        for child in children {
            let size = child.measure(ProposedSize(rect.size), context)
            guard let target else {
                // The anchor is not on screen: nothing to hang the panel on.
                child.frame = Rect(x: rect.minX, y: rect.minY, width: 0, height: 0)
                continue
            }
            let x = max(rect.minX, min(target.minX, rect.maxX - size.width))
            var y = target.maxY + gap
            if y + size.height > rect.maxY, target.minY - gap - size.height >= rect.minY { y = target.minY - gap - size.height }
            child.frame = Rect(x: x, y: y, width: size.width, height: size.height)
        }
    }

    private static func frame(of anchor: AnchorID, in node: LayoutNode) -> Rect? {
        if node.anchor == anchor { return node.frame }
        for child in node.children {
            if let found = frame(of: anchor, in: child) { return found }
        }
        return nil
    }
}

public struct _PopoverModifier<Content: XView, Panel: XView>: XView, _PrimitiveXView {
    public typealias Body = Never
    let content: Content
    let isPresented: Bool
    let anchor: AnchorID
    let gap: Double
    let panel: Panel

    @XUIActor
    func _lower(id: StateIdentity, store: StateStore) async -> [LayoutNode] {
        let base = LayoutNode(layout: PassthroughLayout(),
                              children: await lower(content, id: id.child(type: Content.self, index: 0), store: store))
        guard isPresented else { return [base] }
        let panelNode = LayoutNode(layout: PassthroughLayout(),
                                   children: await lower(panel, id: id.child(type: Panel.self, index: 1), store: store))
        // A press on the panel where it has no control of its own is the panel's: it does not reach what is under it.
        panelNode.tapGesture = {}
        panelNode.tapGestureAfterChildren = true
        let layer = LayoutNode(layout: PopoverLayout(anchor: anchor, base: base, gap: gap), children: [panelNode])
        layer.liftsInput = true
        let root = LayoutNode(layout: DecorationLayout(kind: .overlay, alignment: .center), children: [base, layer])
        root.floorsLiftedInput = true
        return [root]
    }
}

public extension XView {
    /// A panel hung under the view marked `.anchor(anchor)` inside this view, painted over everything in it.
    ///
    /// Unlike a sheet it takes nothing away from the view it is over: there is no scrim, and every control outside the
    /// panel works while it is open (the panel's own controls win where it covers others). It closes when the caller
    /// flips `isPresented`, usually from the control it hangs under. Size the panel with `.frame`. With the anchor not on
    /// screen nothing is shown.
    func popover<Panel: XView>(isPresented: Bool, anchor: AnchorID, gap: Double = 4,
                                @XViewBuilder content: () -> Panel) -> _PopoverModifier<Self, Panel> {
        _PopoverModifier(content: self, isPresented: isPresented, anchor: anchor, gap: gap, panel: content())
    }
}
