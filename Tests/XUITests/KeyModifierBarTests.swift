import Foundation
import Testing
import XRender
import XUI
@testable import XUIHost

private final class ModifierCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: KeyModifiers = []
    var value: KeyModifiers { lock.withLock { stored } }
    func set(_ value: KeyModifiers) { lock.withLock { stored = value } }
}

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

@Test @XUIActor func heldModifierCanBeUsedByASecondPointer() async throws {
    let state = KeyModifierState()
    let observed = ModifierCapture()
    let host = XUIHost(size: RenderSize(width: 270, height: 48), keyModifierState: state)
    let view = HStack(spacing: 8) {
        KeyModifierBar(items: [.init(id: "shift", modifier: .shift, symbol: "⇧", title: "SHIFT")])
            .frame(width: 180, height: 44)
        Text("TARGET", size: 10, color: .white).frame(width: 80, height: 44)
            .onTapGesture(id: "target", label: "Target") { observed.set(state.snapshot.effective) }
    }
    let frame = await host.render(view)
    let modifier = try #require(frame.layout.tapGestures.first { $0.id == "modifier.shift" })
    let target = try #require(frame.layout.tapGestures.first { $0.id == "target" })
    let modifierPoint = RenderPoint(x: Float(modifier.rect.midX), y: Float(modifier.rect.midY))
    let targetPoint = RenderPoint(x: Float(target.rect.midX), y: Float(target.rect.midY))

    #expect(host.pointer(.init(id: 1, phase: .began, position: modifierPoint, timestamp: 1), in: frame))
    #expect(state.snapshot.effective == .shift)
    #expect(host.pointer(.init(id: 2, phase: .began, position: targetPoint, timestamp: 1.1), in: frame))
    #expect(host.pointer(.init(id: 2, phase: .ended, position: targetPoint, timestamp: 1.2), in: frame))
    #expect(observed.value == .shift)
    #expect(host.pointer(.init(id: 1, phase: .ended, position: modifierPoint, timestamp: 1.7), in: frame))
    #expect(state.snapshot.effective.isEmpty)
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
