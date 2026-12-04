import Testing
@testable import XUI

@XUIActor
private func frames(_ view: some XView, canvas: Size = Size(width: 300, height: 200)) async -> [Rect] {
    let surface = RecordingCanvas()
    await LayoutHost(canvas: canvas).render(view, into: surface)
    return surface.fills.map(\.rect)
}

@Test @XUIActor func backgroundDoesNotChangeContentSize() async {
    let view = Color.white
        .frame(width: 80, height: 50)
        .background { Color.black }

    let f = await frames(view)
    #expect(f[0].isApproximately(Rect(x: 0, y: 0, width: 80, height: 50)))
    #expect(f[1].isApproximately(Rect(x: 0, y: 0, width: 80, height: 50)))
}

@Test @XUIActor func overlayDoesNotChangeContentSize() async {
    let view = Color.black
        .frame(width: 80, height: 50)
        .overlay { Color.white.frame(width: 20, height: 10) }

    let f = await frames(view)
    #expect(f[0].isApproximately(Rect(x: 0, y: 0, width: 80, height: 50)))
    #expect(f[1].isApproximately(Rect(x: 30, y: 20, width: 20, height: 10)))
}

@Test @XUIActor func overlayHonoursAlignment() async {
    let view = Color.black
        .frame(width: 80, height: 50)
        .overlay(alignment: .bottomTrailing) {
            Color.white.frame(width: 20, height: 10)
        }

    let f = await frames(view)
    #expect(f[1].isApproximately(Rect(x: 60, y: 40, width: 20, height: 10)))
}

@Test @XUIActor func backgroundPaintsBehindContent() async {
    let view = Color.white
        .frame(width: 80, height: 50)
        .background { Color.black }

    let f = await frames(view)
    #expect(f.count == 2)
    #expect(f[0].isApproximately(Rect(x: 0, y: 0, width: 80, height: 50)))
    #expect(f[1].isApproximately(Rect(x: 0, y: 0, width: 80, height: 50)))
}

// MARK: sheet

@XUIActor
private func render(_ view: some XView, canvas: Size = Size(width: 300, height: 200)) async -> RenderResult {
    await LayoutHost(canvas: canvas).render(view, into: RecordingCanvas())
}

private func sheetScreen(presented: Bool, dismissed: @escaping @Sendable () -> Void = {}) -> some XView {
    Color.white
        .frame(width: 300, height: 200)
        .onTapGesture(id: "base", label: "base") {}
        .control(XControl(id: "base-c", label: "base"))
        .sheet(isPresented: presented, onDismiss: dismissed) {
            Color.black
                .frame(width: .fraction(.golden), height: .fraction(.golden))
                .onTapGesture(id: "inner", label: "inner") {}
                .control(XControl(id: "inner-c", label: "inner", scope: "content"))
        }
}

@Test @XUIActor func sheetPaintsCentredAtFractionOfBase() async {
    let surface = RecordingCanvas()
    await LayoutHost(canvas: Size(width: 300, height: 200)).render(sheetScreen(presented: true), into: surface)
    let inner = surface.fills.last!.rect
    #expect(abs(inner.width - 300 * 0.618_033_988_749_895) < 0.001)
    #expect(abs(inner.height - 200 * 0.618_033_988_749_895) < 0.001)
    #expect(abs(inner.midX - 150) < 0.001 && abs(inner.midY - 100) < 0.001)
}

@Test @XUIActor func sheetBlocksBaseInputAndScopesItsOwnControls() async {
    let r = await render(sheetScreen(presented: true))
    #expect(r.tapGestures.compactMap(\.id).contains("base") == false)
    #expect(r.controls.map(\.control.id) == ["inner-c"])
    #expect(r.controls.first?.control.scope == "sheet")
}

@Test @XUIActor func sheetContentTapBeatsScrimAndScrimDismisses() async {
    let dismissed = LogBox<Void>()
    let r = await render(sheetScreen(presented: true) { dismissed.append(()) })
    var hit = ""
    if let g = r.tapGestures.first(where: { $0.rect.contains(Point(x: 150, y: 100)) }) { hit = g.id ?? "" }
    #expect(hit == "inner")
    #expect(r.tap(Point(x: 5, y: 5)))
    #expect(dismissed.count == 1)
}

@Test @XUIActor func sheetClosedLeavesBaseInteractive() async {
    let r = await render(sheetScreen(presented: false))
    #expect(r.tapGestures.compactMap(\.id) == ["base"])
    #expect(r.controls.map(\.control.id) == ["base-c"])
}

// MARK: popover

/// A base with two taps, one of them the anchor at the top left, and a popover panel of 80 x 60 with a tap of its own.
private func popoverScreen(presented: Bool, anchorAt alignment: Alignment = .topLeading) -> some XView {
    ZStack(alignment: alignment) {
        Color.white.frame(width: 300, height: 200).onTapGesture(id: "base", label: "base") {}
        Color.gray.frame(width: 40, height: 20).onTapGesture(id: "chip", label: "chip") {}.anchor("chip")
    }
    .popover(isPresented: presented, anchor: "chip") {
        Color.black.frame(width: 80, height: 60).onTapGesture(id: "inner", label: "inner") {}
    }
}

@Test @XUIActor func popoverHangsUnderItsAnchor() async {
    let surface = RecordingCanvas()
    await LayoutHost(canvas: Size(width: 300, height: 200)).render(popoverScreen(presented: true), into: surface)
    let panel = surface.fills.last!.rect
    #expect(panel == Rect(x: 0, y: 24, width: 80, height: 60), "flush with the anchor's leading edge, a gap under it")
}

@Test @XUIActor func popoverStaysInsideTheBase() async {
    let surface = RecordingCanvas()
    await LayoutHost(canvas: Size(width: 300, height: 200)).render(popoverScreen(presented: true, anchorAt: .bottomTrailing), into: surface)
    let panel = surface.fills.last!.rect
    #expect(panel == Rect(x: 220, y: 116, width: 80, height: 60), "no room under the anchor: over it, and inside the right edge")
}

@Test @XUIActor func popoverLeavesTheBaseLiveAndItsOwnControlsWinWhereItCovers() async {
    let r = await render(popoverScreen(presented: true))
    let ids = r.tapGestures.compactMap(\.id)
    #expect(ids.contains("base") && ids.contains("chip"), "nothing is taken from the base")
    // First match wins: the panel's tap comes before the base's.
    #expect(ids.firstIndex(of: "inner")! < ids.firstIndex(of: "base")!)
    let closed = await render(popoverScreen(presented: false))
    #expect(closed.tapGestures.compactMap(\.id).contains("inner") == false)
}
