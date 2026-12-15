import Testing
import XRender
import XUI
@testable import XUIHost

/// A kept subtree painted from what it painted before shows the same commands, and takes the same input, as one walked.
private final class Live: @unchecked Sendable {
    var level = 0.2
    var addsInput = false
}

private struct Kept: XView {
    let live: Live
    var body: some XView {
        let live = live
        return VStack(alignment: .leading, spacing: 2) {
            XUI.Text("fixed")
            DrawLayer { rect, context in
                context.canvas.fillRect(Rect(x: rect.x, y: rect.y, width: rect.width * live.level, height: rect.height),
                                        color: XColorValue(1, 0, 0))
                if live.addsInput { context.addDragGesture(rect, gesture: DragGesture()) }
            }
            .frame(width: 100, height: 10)
            XUI.Color(XColorValue(0, 0, 1)).frame(width: 20, height: 20).onTapGesture(id: "blue", label: "Blue") {}
                .anchor("blue")
            // One kept inside another, turned and cut.
            RetainedLayout(size: Size(width: 80, height: 30), revision: 0) {
                VStack(spacing: 0) {
                    XUI.Text("inner")
                    DrawLayer { rect, context in
                        context.canvas.fillRect(Rect(x: rect.x, y: rect.y, width: rect.width, height: rect.height * live.level),
                                                color: XColorValue(0, 1, 0))
                    }
                    .frame(width: 60, height: 12)
                }
                .scaleEffect(x: 0.9, y: 0.9)
                .clipped()
            }
        }
    }
}

private struct RecordApp: XApp {
    let live: Live
    let delegate = RecordDelegate()
    var body: some XView {
        let live = live
        return VStack(alignment: .leading, spacing: 4) {
            RetainedLayout(size: Size(width: 120, height: 100), revision: 0) { Kept(live: live) }
            XUI.Text("around it")
        }
    }
}

private final class RecordDelegate: XAppDelegate, Sendable {}

@XUIActor
private func walked(_ level: Double, addsInput: Bool = false) async -> XUIFrame {
    let live = Live()
    live.level = level
    live.addsInput = addsInput
    return await XAppSession(RecordApp(live: live)).render(time: 1, layoutRevision: 0)
}

private func sameInput(_ a: XUIFrame, _ b: XUIFrame) -> Bool {
    a.layout.tapGestures.map(\.rect) == b.layout.tapGestures.map(\.rect)
        && a.layout.controls.map(\.rect) == b.layout.controls.map(\.rect)
        && a.layout.dragGestures.map(\.rect) == b.layout.dragGestures.map(\.rect)
        && a.layout.anchors["blue"] == b.layout.anchors["blue"]
}

@Test @XUIActor
func aKeptSubtreePaintedAgainFromItsRecordShowsWhatAWalkShows() async {
    let live = Live()
    let session = XAppSession(RecordApp(live: live))
    let first = await session.render(time: 0, layoutRevision: 0)
    live.level = 0.7
    let again = await session.render(time: 1, layoutRevision: 0)
    #expect(again.stats.layoutPasses == 0)
    #expect(first.stats.paintedFromRecords == 0)
    #expect(again.stats.paintedFromRecords == 1, "the kept subtree, and the one in it with it, is not walked")

    let walk = await walked(0.7)
    #expect(again.scene.commands == walk.scene.commands)
    #expect(again.scene.commands != first.scene.commands, "what reads live data is drawn as it stands now")
    #expect(sameInput(again, walk))
    let blue = again.layout.anchors["blue"]
    #expect(blue != nil)
    if let blue { #expect(again.layout.tap(Point(x: blue.x + 5, y: blue.y + 5))) }
}

@Test @XUIActor
func aDrawThatAddsInputIsWalkedAndStillShowsWhatAWalkShows() async {
    let live = Live()
    let session = XAppSession(RecordApp(live: live))
    _ = await session.render(time: 0, layoutRevision: 0)
    // Kept without input from the draw, then the draw adds some: the record is let go, and the subtree is walked.
    live.addsInput = true
    live.level = 0.5
    let again = await session.render(time: 1, layoutRevision: 0)
    let walk = await walked(0.5, addsInput: true)
    #expect(again.scene.commands == walk.scene.commands)
    #expect(sameInput(again, walk))
    #expect(again.layout.dragGestures.count == 1)
    let later = await session.render(time: 2, layoutRevision: 0)
    #expect(later.scene.commands == walk.scene.commands)
    #expect(sameInput(later, walk))
}
