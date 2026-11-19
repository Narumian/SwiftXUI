import Testing
import XRender
import XUI
import XUIHost

@Test @XUIActor
func manualScrollHoldsAndDirectionalFocusOnlyRevealsItsOwnViewport() async throws {
    let host = XUIHost(size: RenderSize(width: 300, height: 160))
    let text = Binding<String>(get: { "" }, set: { _ in })
    let view = HStack(spacing: 0) {
        ScrollView {
            VStack(spacing: 0) {
                TextField("First", text: text, id: "first").frame(height: 48)
                Spacer().frame(height: 214)
                TextField("Last", text: text, id: "last").frame(height: 48)
            }
        }
        .frame(width: 150)
        ScrollView {
            Text("Other viewport").frame(height: 310).anchor("other")
        }
        .frame(width: 150)
    }

    func control(_ id: ControlID, in frame: XUIFrame) throws -> ResolvedControl {
        try #require(frame.layout.controls.first { $0.control.id == id })
    }

    let initial = await host.render(view)
    #expect(host.focusStore.selectedID == "first")
    let y = try control("first", in: initial).rect.minY
    #expect(host.scroll(at: RenderPoint(x: 75, y: 80), by: RenderPoint(x: 0, y: -70), in: initial))
    let scrolled = await host.render(view)
    #expect(try control("first", in: scrolled).rect.minY == y - 70)
    let repainted = await host.render(view)
    #expect(try control("first", in: repainted).rect.minY == y - 70)

    #expect(host.gamepad(.direction(.down), in: repainted))
    let revealed = await host.render(view)
    #expect(host.focusStore.selectedID == "last")
    let last = try control("last", in: revealed).rect
    #expect(last.maxY <= 160)
    #expect(revealed.layout.anchors["other"] == initial.layout.anchors["other"])

    #expect(host.scroll(at: RenderPoint(x: 75, y: 80), by: RenderPoint(x: 0, y: 150), in: revealed))
    _ = await host.render(view)
    let returned = await host.render(view)
    #expect(try control("first", in: returned).rect.minY == y)
    #expect(host.focusStore.selectedID == "last")
}
