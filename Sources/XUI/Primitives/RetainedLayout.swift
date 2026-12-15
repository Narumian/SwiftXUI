/// A fixed-size subtree whose declaration and layout are kept between frames. Its children are offered `size` and
/// positioned from the top-leading corner.
///
/// Change `revision` when values the subtree captures change. What else it reads while it is declared is followed for
/// it: its own state (`@XState`, a text field's, a scroll position's), the environment, the keyboard's modifiers and
/// focus. A subtree that asks to be laid out again next frame (an animation) is declared again until it settles; while
/// something is dragged nothing is kept. Gestures, menus, drags and drops inside work as anywhere. `DrawLayer` reads
/// live data when it paints; its size and the rest of the layout must stay independent of that data.
public struct RetainedLayout<Revision: Equatable & Sendable, Content: XView>: XView, _PrimitiveXView {
    public typealias Body = Never

    private let size: Size
    private let revision: Revision
    private let content: @Sendable () -> Content

    public init(size: Size, revision: Revision, @XViewBuilder content: @escaping @Sendable () -> Content) {
        self.size = size
        self.revision = revision
        self.content = content
    }

    private struct LayoutKey: Equatable {
        let revision: Revision
        let frame: Rect
        let canvas: Size
        let measurementRevision: UInt64
        let keepRevision: UInt64
        let direction: LayoutDirection
        let insets: EdgeInsets
    }

    private struct Entry {
        let key: LayoutKey
        let children: [LayoutNode]
        let reads: StateStore.Reads
    }

    @XUIActor
    func _lower(id: StateIdentity, store: StateStore) async -> [LayoutNode] {
        let cache = store.box(for: id.child(type: Self.self)) { nil as Entry? }
        let node = LayoutNode(layout: FixedSizeLayout(size: size))
        let environmentObjects = _EnvironmentObjectContext.current
        node.lazyChildrenArePlaced = true
        node.lazyChildren = { frame, context in
            var key: LayoutKey?
            if let measured = context.measurementRevision, let kept = context.keepRevision {
                key = LayoutKey(revision: revision, frame: frame, canvas: context.referenceSize, measurementRevision: measured,
                                keepRevision: kept, direction: context.environment.layoutDirection,
                                insets: context.environment.safeAreaInsets)
            }
            if let key, let entry = cache.value, entry.key == key, store.stillHolds(entry.reads) {
                if XViewProfiler.isEnabled { XViewProfiler.recordCount("retained_layout_hit", type: "RetainedLayout") }
                store.revisit(entry.reads)
                return entry.children
            }

            if XViewProfiler.isEnabled { XViewProfiler.recordCount("retained_layout_miss", type: "RetainedLayout") }
            // Placing declares what is declared lazily inside (a GeometryReader's content): its state is read too.
            let (placed, reads) = await store.recordReads {
                await _EnvironmentObjectContext.$current.withValue(environmentObjects) {
                    let root = LayoutNode(layout: RootLayout(), children: await lower(content(), id: id, store: store))
                    root.keepsPainting = true
                    await LayoutEngine.place(root, in: frame, context)
                    return [root]
                }
            }
            // A cache, not state a view reads: storing it must not make the host place the window again.
            cache.storeWithoutRelayout(key.map { Entry(key: $0, children: placed, reads: reads) })
            return placed
        }
        return [node]
    }
}
