import Testing
@testable import XUI

private let gridCanvas = Size(width: 100, height: 200)

@XUIActor
private func renderGrid(
    axis: Axis = .vertical, tracks: Int = 2, count: Int = 1000, length: GridItemLength = .fixed(50),
    spacing: Double = 0, resetKey: String = "", canvas: Size = gridCanvas, store: StateStore
) async -> (RecordingCanvas, RenderResult) {
    let view = LazyGrid(axis: axis, tracks: tracks, count: count, length: length, spacing: spacing, resetKey: resetKey) { index, size in
        Color.red.frame(width: .pt(size.width), height: .pt(size.height))
            .onTapGesture(id: "cell.\(index)", label: "cell \(index)") {}
    }
    let surface = RecordingCanvas()
    let result = await LayoutHost(canvas: canvas).render(view, into: surface, store: store)
    return (surface, result)
}

@Test
func gridGeometryFindsVisibleRows() {
    let geometry = LazyGridGeometry(axis: .vertical, tracks: 2, count: 1000, spacing: 0, length: .fixed(50), viewport: gridCanvas)
    #expect(geometry.rowCount == 500)
    #expect(geometry.visibleRows(at: 0) == 0..<4)
    #expect(geometry.visibleRows(at: 25) == 0..<5)
    #expect(geometry.visibleRows(at: 100) == 2..<6)
    #expect(geometry.maxOffset == 500 * 50 - 200)
}

@Test
func gridAnchorRoundTripsThroughOffset() {
    let geometry = LazyGridGeometry(axis: .vertical, tracks: 3, count: 100, spacing: 4, length: .fixed(46), viewport: gridCanvas)
    let anchor = geometry.anchor(for: 333)
    #expect(anchor.item % 3 == 0)
    #expect(geometry.offset(anchorItem: anchor.item, intra: anchor.intra) == 333)
}

@Test
func gridAspectLengthFollowsTheCrossExtent() {
    let vertical = LazyGridGeometry(axis: .vertical, tracks: 2, count: 10, spacing: 0, length: .aspect(2), viewport: Size(width: 100, height: 100))
    #expect(vertical.itemSize == Size(width: 50, height: 25))
    let horizontal = LazyGridGeometry(axis: .horizontal, tracks: 2, count: 10, spacing: 0, length: .aspect(2), viewport: Size(width: 100, height: 100))
    #expect(horizontal.itemSize == Size(width: 100, height: 50))
}

@Test @XUIActor
func gridBuildsOnlyTheVisibleRows() async {
    let (surface, result) = await renderGrid(store: StateStore())
    #expect(surface.fills.count == 8)
    #expect(result.tapGestures.count == 8)
    #expect(surface.fills.first?.rect == Rect(x: 0, y: 0, width: 50, height: 50))
    #expect(surface.fills.last?.rect == Rect(x: 50, y: 150, width: 50, height: 50))
}

@Test @XUIActor
func gridBuildsNothingForAnEmptyCollection() async {
    let (surface, result) = await renderGrid(count: 0, store: StateStore())
    #expect(surface.fills.isEmpty)
    #expect(result.dragGestures.count == 1)
}

@Test @XUIActor
func horizontalGridScrollsAlongX() async {
    let (surface, _) = await renderGrid(axis: .horizontal, tracks: 2, count: 1000, length: .fixed(50), canvas: Size(width: 200, height: 100), store: StateStore())
    #expect(surface.fills.count == 8)
    #expect(surface.fills.last?.rect == Rect(x: 150, y: 50, width: 50, height: 50))
}

@Test @XUIActor
func gridScrollsWhenDragged() async {
    let store = StateStore()
    let (_, initial) = await renderGrid(store: store)
    var runtime = GestureRuntime()
    let h1 = runtime.handle(PointerInput(id: 1, phase: .began, position: Point(x: 50, y: 150)), in: initial)
    #expect(h1)
    let h2 = runtime.handle(PointerInput(id: 1, phase: .moved, position: Point(x: 50, y: 70)), in: initial)
    #expect(h2)
    let h3 = runtime.handle(PointerInput(id: 1, phase: .ended, position: Point(x: 50, y: 70)), in: initial)
    #expect(h3)

    let (surface, _) = await renderGrid(store: store)
    #expect(surface.fills.first?.rect == Rect(x: 0, y: -30, width: 50, height: 50))
}

@Test @XUIActor
func gridStaysInsideItsContent() async {
    let store = StateStore()
    let (_, initial) = await renderGrid(count: 6, store: store)
    var runtime = GestureRuntime()
    _ = runtime.handle(PointerInput(id: 1, phase: .began, position: Point(x: 50, y: 190)), in: initial)
    _ = runtime.handle(PointerInput(id: 1, phase: .moved, position: Point(x: 50, y: 0)), in: initial)
    _ = runtime.handle(PointerInput(id: 1, phase: .ended, position: Point(x: 50, y: 0)), in: initial)

    // 3 rows of 50 = 150 < 200: nothing to scroll, the first row stays put.
    let (surface, _) = await renderGrid(count: 6, store: store)
    #expect(surface.fills.first?.rect == Rect(x: 0, y: 0, width: 50, height: 50))
}

@Test @XUIActor
func gridKeepsItsPlaceWhenTheTrackCountChanges() async {
    let store = StateStore()
    let (_, initial) = await renderGrid(tracks: 2, store: store)
    var runtime = GestureRuntime()
    _ = runtime.handle(PointerInput(id: 1, phase: .began, position: Point(x: 50, y: 190)), in: initial)
    _ = runtime.handle(PointerInput(id: 1, phase: .moved, position: Point(x: 50, y: 40)), in: initial)
    _ = runtime.handle(PointerInput(id: 1, phase: .ended, position: Point(x: 50, y: 40)), in: initial)
    _ = await renderGrid(tracks: 2, store: store)

    // 150 pt scrolled with 2 columns = 3 rows = items 6… ; with 3 columns row 2 starts at item 6.
    let (surface, _) = await renderGrid(tracks: 3, store: store)
    let top = surface.fills.first?.rect
    #expect(top?.y == 0)
}

@Test @XUIActor
func gridReturnsToTheStartWhenItsResetKeyChanges() async {
    let store = StateStore()
    let (_, initial) = await renderGrid(resetKey: "a", store: store)
    var runtime = GestureRuntime()
    _ = runtime.handle(PointerInput(id: 1, phase: .began, position: Point(x: 50, y: 190)), in: initial)
    _ = runtime.handle(PointerInput(id: 1, phase: .moved, position: Point(x: 50, y: 40)), in: initial)
    _ = runtime.handle(PointerInput(id: 1, phase: .ended, position: Point(x: 50, y: 40)), in: initial)
    _ = await renderGrid(resetKey: "a", store: store)

    let (surface, _) = await renderGrid(resetKey: "b", store: store)
    #expect(surface.fills.first?.rect == Rect(x: 0, y: 0, width: 50, height: 50))
}

@Test @XUIActor
func gridScrollsWithTheWheelAndStaysInsideItsContent() async {
    let store = StateStore()
    let (_, initial) = await renderGrid(store: store)
    #expect(initial.scroll(at: Point(x: 50, y: 100), by: Point(x: 0, y: -80)))
    let (surface, scrolled) = await renderGrid(store: store)
    #expect(surface.fills.first?.rect == Rect(x: 0, y: -30, width: 50, height: 50))

    // Scrolling back past the start stops at the start.
    #expect(scrolled.scroll(at: Point(x: 50, y: 100), by: Point(x: 0, y: 500)))
    let (atStart, _) = await renderGrid(store: store)
    #expect(atStart.fills.first?.rect == Rect(x: 0, y: 0, width: 50, height: 50))
}

/// A grid given a reset key starts at the top with a key it has not stored yet. The key used to be stored only when the
/// position moved, so such a grid started over on every frame and no scroll ever took hold.
@Test @XUIActor
func gridWithAResetKeyScrolls() async {
    let store = StateStore()
    let (_, initial) = await renderGrid(resetKey: "a", store: store)
    #expect(initial.scroll(at: Point(x: 50, y: 100), by: Point(x: 0, y: -80)))
    let (surface, scrolled) = await renderGrid(resetKey: "a", store: store)
    #expect(surface.fills.first?.rect == Rect(x: 0, y: -30, width: 50, height: 50))

    // A new key still brings it back to the start, and it scrolls from there too.
    let (restarted, fresh) = await renderGrid(resetKey: "b", store: store)
    #expect(restarted.fills.first?.rect == Rect(x: 0, y: 0, width: 50, height: 50))
    _ = scrolled
    #expect(fresh.scroll(at: Point(x: 50, y: 100), by: Point(x: 0, y: -30)))
    let (again, _) = await renderGrid(resetKey: "b", store: store)
    #expect(again.fills.first?.rect == Rect(x: 0, y: -30, width: 50, height: 50))
}

// MARK: - Pinned containers

/// a            0
///   b          1
///     c        2
///       x      3
///       y      4
///   d          5
/// e            6
private let outline = GridHierarchy(depths: [0, 1, 2, 3, 3, 1, 0])
private let pinViewport = Size(width: 100, height: 200)

private func pinGeometry() -> LazyGridGeometry {
    LazyGridGeometry(axis: .vertical, tracks: 1, count: 7, spacing: 0, length: .fixed(50), viewport: pinViewport)
}

@Test
func gridHierarchyFindsContainersAndEnds() {
    #expect(outline.parents == [-1, 0, 1, 2, 2, 0, -1])
    #expect(outline.ends == [6, 5, 5, 4, 5, 6, 7])
    #expect(outline.ancestors(of: 4) == [0, 1, 2])
    #expect(outline.ancestorCount(of: 5) == 1)
    #expect(outline.ancestorCount(of: 6) == 0)
}

@Test
func gridPinsNothingAtTheTopLevel() {
    #expect(pinGeometry().pinned(at: 0, hierarchy: outline).isEmpty)
}

@Test
func gridPinsTheChainAboveTheFirstRow() {
    // At 100 the list starts at c; a, b, c are pinned and the rows x, y that scrolled under them stay hidden.
    let pinned = pinGeometry().pinned(at: 100, hierarchy: outline)
    #expect(pinned == [GridPinnedItem(item: 0, y: 0), GridPinnedItem(item: 1, y: 50), GridPinnedItem(item: 2, y: 100)])
}

@Test
func gridPushesPinnedContainersOutTogetherWhenTheyEndTogether() {
    // At 150 b and c end together: c slides up, b goes with it, tucked under a, which holds on.
    #expect(pinGeometry().pinned(at: 150, hierarchy: outline) == [GridPinnedItem(item: 0, y: 0), GridPinnedItem(item: 2, y: 50)])
    // At 200 only a is left.
    #expect(pinGeometry().pinned(at: 200, hierarchy: outline) == [GridPinnedItem(item: 0, y: 0)])
}

/// a            0
///   b          1
///     c        2
///       x      3
///     c2       4
///       y      5
///   d          6
private let swapOutline = GridHierarchy(depths: [0, 1, 2, 3, 2, 3, 1])

@Test
func gridKeepsTheParentWhenOnlyTheDeepestContainerChanges() {
    // c ends while b goes on with c2: c slides up under b, b does not move.
    #expect(pinGeometry().pinned(at: 75, hierarchy: swapOutline)
            == [GridPinnedItem(item: 0, y: 0), GridPinnedItem(item: 1, y: 50), GridPinnedItem(item: 2, y: 75)])
    // Once c is under b it is not drawn at all.
    #expect(pinGeometry().pinned(at: 150, hierarchy: swapOutline) == [GridPinnedItem(item: 0, y: 0), GridPinnedItem(item: 1, y: 50)])
}

@Test
func gridPinsNothingForSeveralTracks() {
    let geometry = LazyGridGeometry(axis: .vertical, tracks: 2, count: 7, spacing: 0, length: .fixed(50), viewport: pinViewport)
    #expect(geometry.pinned(at: 100, hierarchy: outline).isEmpty)
}

@XUIActor
private func renderPinnedGrid(offsetItem: Int, store: StateStore) async -> RenderResult {
    let view = LazyGrid(axis: .vertical, tracks: 1, count: 7, length: .fixed(50), spacing: 0,
                        initialPosition: GridScrollPosition(item: offsetItem, intra: 0), hierarchy: outline,
                        pinned: { index, size, _ in
        Color.blue.frame(width: .pt(size.width), height: .pt(size.height))
            .onTapGesture(id: "pinned.\(index)", label: "pinned \(index)") {}
    }) { index, size in
        Color.red.frame(width: .pt(size.width), height: .pt(size.height))
            .onTapGesture(id: "cell.\(index)", label: "cell \(index)") {}
    }
    return await LayoutHost(canvas: pinViewport).render(view, into: RecordingCanvas(), store: store)
}

@Test @XUIActor
func gridPinnedRowsTakeThePointerOverRowsUnderThem() async {
    let result = await renderPinnedGrid(offsetItem: 2, store: StateStore())
    // The row c scrolled to the top is shown pinned, not twice; a tap at the top lands on a pinned row.
    let ids = result.tapGestures.compactMap(\.id)
    #expect(ids.filter { $0 == "cell.2" }.isEmpty)
    #expect(ids.contains("pinned.0") && ids.contains("pinned.2"))
    #expect(result.tapGestures.first(where: { $0.rect.contains(Point(x: 10, y: 120)) })?.id == "pinned.2")
    #expect(result.tapGestures.first(where: { $0.rect.contains(Point(x: 10, y: 170)) })?.id == "cell.5")
}

@Test @XUIActor
func gridRevealPutsAnItemUnderTheContainersPinnedAboveIt() async {
    let view = LazyGrid(axis: .vertical, tracks: 1, count: 7, length: .fixed(50), spacing: 0,
                        reveal: GridReveal(item: 4, token: 1, top: true), hierarchy: outline,
                        pinned: { index, size, _ in
        Color.blue.frame(width: .pt(size.width), height: .pt(size.height)).onTapGesture(id: "pinned.\(index)", label: "") {}
    }) { index, size in
        Color.red.frame(width: .pt(size.width), height: .pt(size.height)).onTapGesture(id: "cell.\(index)", label: "") {}
    }
    let result = await LayoutHost(canvas: pinViewport).render(view, into: RecordingCanvas(), store: StateStore())
    let ids = result.tapGestures.compactMap(\.id)
    #expect(ids.contains("pinned.0") && ids.contains("pinned.1") && ids.contains("pinned.2"))
    #expect(result.tapGestures.first(where: { $0.id == "cell.4" })?.rect.y == 150)
}

@Test
func gridPinnedRowsNeverLeaveAGapAboveThem() {
    var seed: UInt64 = 7
    func next(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
    for _ in 0..<300 {
        var depths: [Int] = []
        var depth = 0
        for _ in 0..<(5 + next(40)) {
            depth = max(0, min(depth + 1, depth + next(3) - 1 - (next(4) == 0 ? 2 : 0)))
            depths.append(depth)
        }
        let hierarchy = GridHierarchy(depths: depths)
        let geometry = LazyGridGeometry(axis: .vertical, tracks: 1, count: depths.count, spacing: 0, length: .fixed(26), viewport: Size(width: 100, height: 200))
        var offset = 0.0
        while offset <= geometry.maxOffset {
            let pinned = geometry.pinned(at: offset, hierarchy: hierarchy)
            if let top = pinned.first {
                #expect(top.y <= 0, "depths \(depths) offset \(offset): pinned \(pinned)")
                // Drawn pinned rows leave no hole between them.
                for (a, b) in zip(pinned, pinned.dropFirst()) { #expect(b.y <= a.y + 26, "depths \(depths) offset \(offset): \(pinned)") }
            }
            offset += 1
        }
    }
}
