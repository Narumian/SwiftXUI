import Foundation

/// How long a grid item is along the scrolling axis.
public enum GridItemLength: Hashable, Sendable {
    /// A fixed length in points.
    case fixed(Double)
    /// width / height of every item; the main length follows the cross length,
    /// so the grid keeps square (1) or 16:9 (16/9) cells whatever the track count.
    case aspect(Double)
}

/// Pure grid arithmetic: which rows are visible and where an item sits. Kept
/// free of views so the scroll window can be tested and benchmarked on its own.
struct LazyGridGeometry: Equatable {
    var axis: Axis
    var tracks: Int
    var count: Int
    var spacing: Double
    var length: GridItemLength
    var viewport: Size

    init(axis: Axis, tracks: Int, count: Int, spacing: Double, length: GridItemLength, viewport: Size) {
        self.axis = axis
        self.tracks = max(1, tracks)
        self.count = max(0, count)
        self.spacing = max(0, spacing)
        self.length = length
        self.viewport = viewport
    }

    var crossViewport: Double { axis.crossLength(viewport) }
    var mainViewport: Double { axis.mainLength(viewport) }

    /// Item length across the scrolling axis (the width of a column in a vertical grid).
    var crossExtent: Double {
        max(0, (crossViewport - spacing * Double(tracks - 1)) / Double(tracks))
    }

    /// Item length along the scrolling axis.
    var mainExtent: Double {
        switch length {
        case .fixed(let value): return max(0, value)
        case .aspect(let ratio):
            guard ratio > 0 else { return 0 }
            return axis == .vertical ? crossExtent / ratio : crossExtent * ratio
        }
    }

    var itemSize: Size { axis.size(main: mainExtent, cross: crossExtent) }
    var pitch: Double { mainExtent + spacing }
    var rowCount: Int { (count + tracks - 1) / tracks }
    var contentMain: Double { rowCount == 0 ? 0 : Double(rowCount) * pitch - spacing }
    var maxOffset: Double { max(0, contentMain - mainViewport) }

    func clamped(_ offset: Double) -> Double { min(max(0, offset), maxOffset) }

    /// Offset for an anchor item plus a fraction of a row, before clamping.
    func offset(anchorItem: Int, intra: Double) -> Double {
        Double(max(0, anchorItem) / tracks) * pitch + intra
    }

    /// The anchor that reproduces `offset`; the first item of the topmost partly visible row.
    func anchor(for offset: Double) -> (item: Int, intra: Double) {
        guard pitch > 0 else { return (0, 0) }
        let row = min(max(0, Int((offset / pitch).rounded(.down))), max(0, rowCount - 1))
        return (row * tracks, offset - Double(row) * pitch)
    }

    /// Rows that touch the viewport at `offset`.
    func visibleRows(at offset: Double) -> Range<Int> {
        guard rowCount > 0, pitch > 0, mainViewport > 0 else { return 0..<0 }
        let first = max(0, Int((offset / pitch).rounded(.down)))
        let last = min(rowCount, Int(((offset + mainViewport) / pitch).rounded(.up)))
        return first < last ? first..<last : 0..<0
    }

    /// Frame of `item` relative to the viewport origin at `offset`.
    func frame(of item: Int, offset: Double) -> Rect {
        let row = item / tracks, track = item % tracks
        let main = Double(row) * pitch - offset
        let cross = Double(track) * (crossExtent + spacing)
        return axis.rect(mainOrigin: main, mainLength: mainExtent, crossOrigin: cross, crossLength: crossExtent)
    }
}

/// Asks a grid to scroll just far enough to show an item. A new `token` is a new request (the same item again after
/// the user scrolled away); the same token is not repeated.
public struct GridReveal: Hashable, Sendable {
    public var item: Int
    public var token: Int
    /// Bring the item to the top of the list even when it is already in sight (jumping to a pinned row).
    public var top: Bool
    public init(item: Int, token: Int, top: Bool = false) { self.item = item; self.token = token; self.top = top }
}

/// The nesting of a one-column list in pre-order, as an outline flattens it: for every item the item that contains it,
/// and where its own contents end. A grid given this can pin the chain of containers above its first visible item.
public struct GridHierarchy: Equatable, Sendable {
    /// The index of the containing item, or -1 at the top level.
    public var parents: [Int]
    /// The index just past the item's last descendant (the item itself plus one when it has none).
    public var ends: [Int]

    public init(parents: [Int] = [], ends: [Int] = []) {
        self.parents = parents
        self.ends = ends
    }

    /// From the depth of every item in pre-order: an item at depth `d` sits in the nearest earlier item shallower than `d`.
    public init(depths: [Int]) {
        var parents = [Int](repeating: -1, count: depths.count)
        var ends = [Int](repeating: depths.count, count: depths.count)
        var open: [Int] = []
        for index in depths.indices {
            while let last = open.last, depths[last] >= depths[index] {
                ends[last] = index
                open.removeLast()
            }
            parents[index] = open.last ?? -1
            open.append(index)
        }
        self.parents = parents
        self.ends = ends
    }

    /// The containers of `item`, outermost first.
    func ancestors(of item: Int) -> [Int] {
        guard parents.indices.contains(item) else { return [] }
        var chain: [Int] = []
        var parent = parents[item]
        while parent >= 0 {
            chain.append(parent)
            parent = parents[parent]
        }
        return chain.reversed()
    }

    func ancestorCount(of item: Int) -> Int {
        guard parents.indices.contains(item) else { return 0 }
        var count = 0
        var parent = parents[item]
        while parent >= 0 { count += 1; parent = parents[parent] }
        return count
    }
}

/// A container held at the top of a list while its contents scroll under it.
struct GridPinnedItem: Equatable {
    var item: Int
    /// Top edge relative to the viewport origin.
    var y: Double
}

extension LazyGridGeometry {
    /// The containers pinned to the top of a one-column list at `offset`: the chain above the first row that is not under
    /// them, each held in its slot (the n-th pinned row sits n rows down), and pushed up out of the way as its own
    /// contents run out. Other track counts pin nothing.
    func pinned(at offset: Double, hierarchy: GridHierarchy) -> [GridPinnedItem] {
        guard tracks == 1, count > 0, pitch > 0, hierarchy.parents.count == count else { return [] }
        let first = min(count - 1, max(0, Int((offset / pitch).rounded(.down))))
        // The rows pinned cover the first rows of the list, so the row that decides what is pinned lies below them.
        // Growing the stack moves that row down, which can add containers; stop when it adds none.
        var stack: [Int] = []
        while true {
            let chain = hierarchy.ancestors(of: min(count - 1, first + stack.count))
            if chain.count > stack.count { stack = chain; continue }
            if chain.count == stack.count { stack = chain }
            break
        }
        // From the innermost out: a container is held in its slot, but never lower than the end of its own contents
        // allows. Only when it ends together with the container it holds does it leave together with it (one row above);
        // otherwise the inner one slides away under it and the outer one stays where it is.
        var ys = [Double](repeating: 0, count: stack.count)
        for slot in stride(from: stack.count - 1, through: 0, by: -1) {
            let item = stack[slot]
            let end = Double(hierarchy.ends[item]) * pitch - offset
            var y = min(Double(slot) * pitch, end - pitch)
            if slot + 1 < stack.count, hierarchy.ends[stack[slot + 1]] == hierarchy.ends[item] { y = min(y, ys[slot + 1] - pitch) }
            ys[slot] = y
        }
        // A container that has slid off the top, or all the way under the one that holds it, is not drawn.
        var result: [GridPinnedItem] = []
        var coveredTo = -Double.infinity
        for slot in stack.indices {
            defer { coveredTo = max(coveredTo, ys[slot]) }
            guard ys[slot] + mainExtent > 0, ys[slot] > coveredTo else { continue }
            result.append(GridPinnedItem(item: stack[slot], y: ys[slot]))
        }
        return result
    }
}

/// A position in a lazy grid, measured from the first item and the distance into its row.
/// A model can keep this value when a view's transient state is rebuilt.
public struct GridScrollPosition: Equatable, Sendable {
    public var item: Int
    public var intra: Double

    public init(item: Int = 0, intra: Double = 0) {
        self.item = max(0, item)
        self.intra = intra.isFinite ? intra : 0
    }
}

/// A virtualized, scrolling grid: only the rows inside the viewport are built,
/// so a folder of 100 000 files costs what a screenful costs. Scrolls along
/// `axis` (use `.horizontal` for a filmstrip) and keeps its place by item
/// index, so a change of track count or axis keeps the same items in view.
///
/// `tracks` is the number of columns of a vertical grid or rows of a horizontal
/// one. `resetKey` returns the grid to the start whenever it changes (a new folder).
public struct LazyGrid<Content: XView>: XView {
    let axis: Axis
    let tracks: Int
    let count: Int
    let length: GridItemLength
    let spacing: Double
    let resetKey: String
    let reveal: GridReveal?
    let initialPosition: GridScrollPosition?
    let onPositionChange: (@Sendable (GridScrollPosition) -> Void)?
    let hierarchy: GridHierarchy?
    let pinnedContent: (@Sendable (Int, Size, Bool) -> Content)?
    let content: @Sendable (Int, Size) -> Content

    /// - Parameters:
    ///   - hierarchy: for a one-column list, which item contains which. With `pinned` it holds the containers of the
    ///     first visible item at the top, so a long scroll still says where it is.
    ///   - pinned: the view of a pinned item, given its index, size, and whether it is the lowest one pinned.
    public init(
        axis: Axis = .vertical,
        tracks: Int = 1,
        count: Int,
        length: GridItemLength,
        spacing: Double = 4,
        resetKey: String = "",
        reveal: GridReveal? = nil,
        initialPosition: GridScrollPosition? = nil,
        onPositionChange: (@Sendable (GridScrollPosition) -> Void)? = nil,
        hierarchy: GridHierarchy? = nil,
        pinned: (@Sendable (_ index: Int, _ size: Size, _ isLowest: Bool) -> Content)? = nil,
        @XViewBuilder content: @escaping @Sendable (_ index: Int, _ size: Size) -> Content
    ) {
        self.axis = axis
        self.tracks = tracks
        self.count = count
        self.length = length
        self.spacing = spacing
        self.resetKey = resetKey
        self.reveal = reveal
        self.initialPosition = initialPosition
        self.onPositionChange = onPositionChange
        self.hierarchy = hierarchy
        self.pinnedContent = pinned
        self.content = content
    }

    public var body: some XView {
        _LazyGridState(axis: axis, tracks: tracks, count: count, length: length,
                       spacing: spacing, resetKey: resetKey, reveal: reveal,
                       initialPosition: initialPosition, onPositionChange: onPositionChange,
                       hierarchy: hierarchy, pinnedContent: pinnedContent, content: content)
    }
}

@Stateful
private struct _LazyGridState<Content: XView>: XView {
    let axis: Axis
    let tracks: Int
    let count: Int
    let length: GridItemLength
    let spacing: Double
    let resetKey: String
    let reveal: GridReveal?
    let initialPosition: GridScrollPosition?
    let onPositionChange: (@Sendable (GridScrollPosition) -> Void)?
    let hierarchy: GridHierarchy?
    let pinnedContent: (@Sendable (Int, Size, Bool) -> Content)?
    let content: @Sendable (Int, Size) -> Content
    @XState private var anchorItem: Int = 0
    @XState private var intra: Double = 0
    @XState private var lastKey: String = ""
    @XState private var lastTranslation: Double = 0
    @XState private var handledReveal: Int = 0
    @XState private var initializedPosition: Bool = false

    init(axis: Axis, tracks: Int, count: Int, length: GridItemLength, spacing: Double,
         resetKey: String, reveal: GridReveal?, initialPosition: GridScrollPosition?,
         onPositionChange: (@Sendable (GridScrollPosition) -> Void)?,
         hierarchy: GridHierarchy?, pinnedContent: (@Sendable (Int, Size, Bool) -> Content)?,
         content: @escaping @Sendable (Int, Size) -> Content) {
        self.axis = axis; self.tracks = tracks; self.count = count; self.length = length
        self.spacing = spacing; self.resetKey = resetKey; self.reveal = reveal
        self.initialPosition = initialPosition; self.onPositionChange = onPositionChange
        self.hierarchy = hierarchy; self.pinnedContent = pinnedContent; self.content = content
    }

    var body: some XView {
        let anchorBox = _anchorItem, intraBox = _intra, keyBox = _lastKey, translationBox = _lastTranslation, revealBox = _handledReveal
        let initializedBox = _initializedPosition
        let keyChanged = keyBox?.value != resetKey
        let initialPosition = initialPosition
        let onPositionChange = onPositionChange
        let useInitialPosition = !(initializedPosition)
        let axis = axis
        _LazyGridPrimitive(
            axis: axis, tracks: tracks, count: count, length: length, spacing: spacing, content: content,
            hierarchy: hierarchy, pinnedContent: pinnedContent,
            reveal: reveal, handledReveal: handledReveal, revealDone: { revealBox?.value = $0 },
            anchorItem: keyChanged ? 0 : (useInitialPosition ? initialPosition?.item ?? anchorItem : anchorItem),
            intra: keyChanged ? 0 : (useInitialPosition ? initialPosition?.intra ?? intra : intra),
            keyChanged: keyChanged,
            dragChanged: { translation in
                guard let intraBox, let translationBox else { return }
                initializedBox?.value = true
                intraBox.value -= translation - translationBox.value
                translationBox.value = translation
            },
            dragEnded: { translationBox?.value = 0 },
            wheel: { delta in
                initializedBox?.value = true
                intraBox?.value -= delta
            },
            normalize: { item, fraction in
                anchorBox?.value = item
                intraBox?.value = fraction
                keyBox?.value = resetKey
                initializedBox?.value = true
                onPositionChange?(GridScrollPosition(item: item, intra: fraction))
            }
        )
    }
}

private struct _LazyGridPrimitive<Content: XView>: XView, _PrimitiveXView {
    typealias Body = Never

    let axis: Axis
    let tracks: Int
    let count: Int
    let length: GridItemLength
    let spacing: Double
    let content: @Sendable (Int, Size) -> Content
    let hierarchy: GridHierarchy?
    let pinnedContent: (@Sendable (Int, Size, Bool) -> Content)?
    let reveal: GridReveal?
    let handledReveal: Int
    let revealDone: @Sendable (Int) -> Void
    let anchorItem: Int
    let intra: Double
    /// The reset key is not the one last stored: the position is the start, and it must be stored with the key even
    /// when it is where the grid already was, or the grid would start over every frame and never scroll.
    let keyChanged: Bool
    let dragChanged: @Sendable (Double) -> Void
    let dragEnded: @Sendable () -> Void
    let wheel: @Sendable (Double) -> Void
    let normalize: @Sendable (Int, Double) -> Void

    @XUIActor
    func _lower(id stateID: StateIdentity, store: StateStore) async -> [LayoutNode] {
        let node = LayoutNode(layout: LazyGridLayout())
        node.clipsToBounds = true
        let axis = axis, dragChanged = dragChanged, dragEnded = dragEnded, wheel = wheel
        node.dragGesture = DragGesture(minimumDistance: 12)
            .onChanged { value in dragChanged(axis == .vertical ? value.translation.y : value.translation.x) }
            .onEnded { _ in dragEnded() }
        node.scrollRegion = (axis, wheel)
        let (tracks, count, length, spacing, content) = (tracks, count, length, spacing, content)
        let (anchorItem, intra, normalize, keyChanged) = (anchorItem, intra, normalize, keyChanged)
        let (reveal, handledReveal, revealDone) = (reveal, handledReveal, revealDone)
        let (hierarchy, pinnedContent) = (hierarchy, pinnedContent)
        let contentType: Any.Type = Content.self
        node.floorsLiftedInput = hierarchy != nil && pinnedContent != nil
        let dragDrop = _EnvironmentObjectContext.currentOrEmpty.object(DragDropStore.self)
        node.lazyChildren = { rect, _ in
            let geometry = LazyGridGeometry(axis: axis, tracks: tracks, count: count, spacing: spacing,
                                            length: length, viewport: rect.size)
            var offset = geometry.clamped(geometry.offset(anchorItem: anchorItem, intra: intra))
            // A lifted view held near an edge scrolls the list under it.
            if let distance = dragDrop?.autoScrollDistance(in: rect, axis: axis), distance != 0 {
                offset = geometry.clamped(offset + distance)
            }
            // Scroll just far enough to show the item a reveal asks for.
            let pinning = pinnedContent != nil ? hierarchy : nil
            if let reveal, reveal.token != handledReveal, reveal.item >= 0, reveal.item < count {
                let top = Double(reveal.item / geometry.tracks) * geometry.pitch
                let bottom = top + geometry.mainExtent
                if let pinning {
                    // The pinned containers cover the top of the list, so an item above the bottom of that stack is out of
                    // sight; it comes to rest just under its own containers, which is where they are pinned.
                    let stack = geometry.pinned(at: offset, hierarchy: pinning)
                    let lead = Double(pinning.ancestorCount(of: reveal.item)) * geometry.pitch
                    let isPinned = stack.contains { $0.item == reveal.item }
                    let covered = (stack.map(\.y).max().map { $0 + geometry.pitch }) ?? 0
                    if reveal.top { offset = top - lead }
                    else if !isPinned && top < offset + covered { offset = top - lead }
                    else if bottom > offset + geometry.mainViewport { offset = bottom - geometry.mainViewport }
                } else if top < offset { offset = top } else if bottom > offset + geometry.mainViewport { offset = bottom - geometry.mainViewport }
                offset = geometry.clamped(offset)
                revealDone(reveal.token)
            }
            let anchor = geometry.anchor(for: offset)
            if keyChanged || anchor.item != anchorItem || anchor.intra != intra { normalize(anchor.item, anchor.intra) }
            let rows = geometry.visibleRows(at: offset)
            guard !rows.isEmpty else { return [] }
            let itemSize = geometry.itemSize
            let stack = pinning.map { geometry.pinned(at: offset, hierarchy: $0) } ?? []
            var cells: [LayoutNode] = []
            cells.reserveCapacity(rows.count * geometry.tracks + stack.count)
            for row in rows {
                for track in 0..<geometry.tracks {
                    let item = row * geometry.tracks + track
                    if item >= geometry.count { break }
                    // A pinned item is drawn in its slot at the top instead of where it scrolled to.
                    if stack.contains(where: { $0.item == item }) { continue }
                    let cell = LayoutNode(
                        layout: PassthroughLayout(),
                        children: await lower(content(item, itemSize), id: stateID.child(type: contentType, index: item), store: store)
                    )
                    var frame = geometry.frame(of: item, offset: offset)
                    frame.x += rect.x
                    frame.y += rect.y
                    cell.frame = frame
                    cells.append(cell)
                }
            }
            if let pinnedContent {
                // Innermost first: an outer one is painted over an inner one sliding away under it.
                for (slot, pinned) in stack.enumerated().reversed() {
                    let cell = LayoutNode(
                        layout: PassthroughLayout(),
                        children: await lower(pinnedContent(pinned.item, itemSize, slot == stack.count - 1),
                                              id: stateID.child(type: contentType, index: pinned.item), store: store)
                    )
                    cell.frame = Rect(x: rect.x, y: rect.y + pinned.y, width: itemSize.width, height: itemSize.height)
                    // Painted over the rows, so it also takes the pointer before them.
                    cell.liftsInput = true
                    cells.append(cell)
                }
            }
            return cells
        }
        return [node]
    }
}

/// Cells arrive with their frames already decided by the grid arithmetic.
struct LazyGridLayout: NodeLayout {
    func sizeThatFits(_ proposal: ProposedSize, _ children: [LayoutNode], _ context: LayoutContext) -> Size {
        proposal.resolved(fallback: Size(width: 10, height: 10))
    }

    func placeChildren(in rect: Rect, _ children: [LayoutNode], _ context: LayoutContext) {}
}
