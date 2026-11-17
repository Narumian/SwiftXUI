import Testing
import XRender
import XUI
@testable import XUIHost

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

@Test @XUIActor func keyModifierBarLongPressIsMomentaryAndDoesNotToggle() async throws {
    let state = KeyModifierState()
    let host = XUIHost(size: RenderSize(width: 180, height: 48), keyModifierState: state)
    let frame = await host.render(KeyModifierBar(items: [
        .init(id: "option", modifier: .option, symbol: "⌥", title: "OPTION")
    ]))
    let target = try #require(frame.layout.tapGestures.first { $0.id == "modifier.option" })
    let point = RenderPoint(x: Float(target.rect.midX), y: Float(target.rect.midY))

    #expect(host.pointer(.init(phase: .began, position: point, timestamp: 1), in: frame))
    #expect(state.snapshot.software == .option)
    #expect(host.pointer(.init(phase: .ended, position: point, timestamp: 1.6), in: frame))
    #expect(state.snapshot.software.isEmpty)
}

@Test @XUIActor func modifierStateChangesInvalidateThePlacedViewTree() async {
    let state = KeyModifierState()
    let host = XUIHost(size: RenderSize(width: 180, height: 48), keyModifierState: state)
    let view = KeyModifierBar(items: [
        .init(id: "option", modifier: .option, symbol: "⌥", title: "OPTION")
    ])

    _ = await host.render(time: nil, layoutRevision: 1) { view }
    state.setSoftware(.option, active: true)
    let updated = await host.render(time: nil, layoutRevision: 1) { view }

    #expect(updated.stats.layoutPasses == 1)
}
