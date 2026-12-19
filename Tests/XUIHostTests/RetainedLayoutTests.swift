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

/// Something that lives outside the views: two numbers, and how many sliders there are with where each stands.
private final class World: @unchecked Sendable {
    var left = 1, right = 1
    var sliders = [0.5]
    var asked = 0
    var declared: [String: Int] = [:]
}

private struct Reader: XView {
    let name: String
    let world: World
    let reads: @Sendable (World) -> String

    var body: some XView {
        world.declared[name, default: 0] += 1
        return XUI.Text(reads(world)).frame(width: 240, height: 20)
    }
}

private struct WorldApp: XApp {
    let world: World
    let delegate = KeptDelegate()
    var body: some XView {
        let world = world
        world.declared["screen", default: 0] += 1
        return VStack(alignment: .leading, spacing: 0) {
            RetainedLayout(size: Size(width: 240, height: 20), revision: 0) {
                Reader(name: "left", world: world) { world in "left \(Observed.read("left") { world.asked += 1; return world.left })" }
            }
            RetainedLayout(size: Size(width: 240, height: 20), revision: 0) {
                Reader(name: "right", world: world) { world in "right \(Observed.read("right") { world.right })" }
            }
            // Declared from how many sliders there are; where each stands is painted.
            RetainedLayout(size: Size(width: 240, height: 20), revision: 0) {
                Reader(name: "sliders", world: world) { world in "\(Observed.read("sliders", { world.sliders }, told: \.count).count) sliders" }
            }
        }
    }
}

@Test @XUIActor
func whatIsReadOfOutsideDeclaresAgainOnlyWhatReadItOnceItIsToldDifferently() async {
    let world = World()
    let session = XAppSession(WorldApp(world: world))
    func texts(_ frame: XUIFrame) -> [String] {
        frame.scene.commands.compactMap { if case .text(let text) = $0 { text.string } else { nil } }
    }
    // The host's own revision never changes: nothing but what was read says the screen is to be declared again.
    var frame = await session.render(time: 0, layoutRevision: 0)
    #expect(world.declared == ["screen": 1, "left": 1, "right": 1, "sliders": 1])

    frame = await session.render(time: 1, layoutRevision: 0)
    frame = await session.render(time: 2, layoutRevision: 0)
    #expect(frame.stats.layoutPasses == 0, "while all reads the same the screen is shown as placed")
    #expect(world.declared == ["screen": 1, "left": 1, "right": 1, "sliders": 1])

    // One of them changes: the screen is declared again, and of the kept parts only the one that read it.
    world.left = 2
    frame = await session.render(time: 3, layoutRevision: 0)
    #expect(frame.stats.layoutPasses > 0)
    #expect(world.declared == ["screen": 2, "left": 2, "right": 1, "sliders": 1])
    #expect(texts(frame).contains("left 2"))
    frame = await session.render(time: 4, layoutRevision: 0)
    #expect(frame.stats.layoutPasses == 0)

    // What is left out of what is told changes nothing; what is told does.
    world.sliders = [0.9]
    frame = await session.render(time: 5, layoutRevision: 0)
    #expect(frame.stats.layoutPasses == 0, "a slider turned declares nothing")
    world.sliders = [0.9, 0.1]
    frame = await session.render(time: 6, layoutRevision: 0)
    #expect(world.declared == ["screen": 3, "left": 2, "right": 1, "sliders": 2])
    #expect(texts(frame).contains("2 sliders"))

    // Back to what it was and away again between two frames: told the same, it is as if nothing happened.
    world.right = 7
    world.right = 1
    frame = await session.render(time: 7, layoutRevision: 0)
    #expect(frame.stats.layoutPasses == 0)

    // Asked once a frame, however many frames pass and whoever holds a reading of it.
    let before = world.asked
    for time in 8..<18 { _ = await session.render(time: Double(time), layoutRevision: 0) }
    #expect(world.asked - before == 10)

    // Read where nothing is declared, nothing is noted and the value is the one read.
    #expect(Observed.read("left") { world.left } == 2)
    #expect(!Observed.isDeclaring)
}
