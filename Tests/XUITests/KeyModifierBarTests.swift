import Testing
import XRender
import XUI
import XUIHost

@Test @XUIActor func keyModifierBarTogglesTheSharedSoftwareModifier() async throws {
    let state = KeyModifierState()
    let host = XUIHost(size: RenderSize(width: 180, height: 48), keyModifierState: state)
    let frame = await host.render(KeyModifierBar(items: [
        .init(id: "shift", modifier: .shift, symbol: "⇧", title: "SHIFT")
    ]))
    let target = try #require(frame.layout.tapGestures.first { $0.id == "modifier.shift" })
    let point = RenderPoint(x: Float(target.rect.midX), y: Float(target.rect.midY))

    #expect(host.pointer(.init(phase: .began, position: point), in: frame))
    #expect(host.pointer(.init(phase: .ended, position: point), in: frame))
    #expect(state.snapshot.software == .shift)
}
