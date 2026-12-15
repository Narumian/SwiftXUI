import Testing
import XRender
import XUI
@testable import XUIHost

private final class KeptProbe: @unchecked Sendable {
    var revision = 0
    var declarations = 0
    var taps = 0
    var asksForNextFrame = false
    var count: StateStore.Box<Int>?
}

private struct KeptContent: XView, _Stateful {
    let probe: KeptProbe
    private var count: StateStore.Box<Int>?

    init(probe: KeptProbe) { self.probe = probe }

    mutating func _installState(id: StateIdentity, store: StateStore) {
        let box = store._xstateBox(id: id, name: "count") { 0 }
        count = box
        probe.count = box
        if probe.asksForNextFrame { store.requireLayoutNextFrame() }
    }

    var body: some XView {
        probe.declarations += 1
        let probe = probe
        return XUI.Text("count \(count?.value ?? 0)")
            .frame(width: 100, height: 40)
            .onTapGesture(id: "kept", label: "Kept") { probe.taps += 1 }
    }
}

private struct KeptApp: XApp {
    let probe: KeptProbe
    let delegate = KeptDelegate()
    var body: some XView {
        let probe = probe
        return VStack(alignment: .leading, spacing: 0) {
            RetainedLayout(size: Size(width: 100, height: 40), revision: probe.revision) { KeptContent(probe: probe) }
            XUI.Text("around it")
        }
    }
}

private final class KeptDelegate: XAppDelegate, Sendable {}

@Test @XUIActor
func aKeptSubtreeKeepsItsControlsAndStateAndIsDeclaredAgainOnlyWhenWhatItReadsChanges() async {
    let probe = KeptProbe()
    let session = XAppSession(KeptApp(probe: probe))
    _ = await session.render(time: 0, layoutRevision: 0)
    #expect(probe.declarations == 1)

    // Everything around it is placed again; it is kept, and a tap on it still lands.
    let around = await session.render(time: 1, layoutRevision: 1)
    #expect(around.stats.layoutPasses == 1)
    #expect(probe.declarations == 1)
    #expect(around.stats.paintedFromRecords > 0, "what it draws is painted as it was painted before")
    #expect(around.layout.tap(Point(x: 10, y: 10)))
    #expect(probe.taps == 1)

    // Its state is kept through the passes that keep it, and a change of it declares it again.
    let box = probe.count
    _ = await session.render(time: 2, layoutRevision: 2)
    _ = await session.render(time: 3, layoutRevision: 3)
    #expect(probe.count === box)
    probe.count?.value = 5
    _ = await session.render(time: 4, layoutRevision: 4)
    #expect(probe.declarations == 2)
    #expect(probe.count === box)
    #expect(probe.count?.value == 5)
    _ = await session.render(time: 5, layoutRevision: 5)
    #expect(probe.declarations == 2)

    // Its own revision, and what it reads from around it (here focus), declare it again.
    probe.revision = 1
    _ = await session.render(time: 6, layoutRevision: 6)
    #expect(probe.declarations == 3)
    session.host.focusStore.selectedID = "somewhere"
    _ = await session.render(time: 7, layoutRevision: 7)
    #expect(probe.declarations == 4)

    // One that asks to be laid out again next frame is declared each pass until it settles.
    probe.asksForNextFrame = true
    probe.revision = 2
    _ = await session.render(time: 8, layoutRevision: 8)
    _ = await session.render(time: 9, layoutRevision: 9)
    #expect(probe.declarations == 6)
    probe.asksForNextFrame = false
    _ = await session.render(time: 10, layoutRevision: 10)
    _ = await session.render(time: 11, layoutRevision: 11)
    #expect(probe.declarations == 7)
}
