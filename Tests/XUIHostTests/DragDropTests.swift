import Foundation
import Testing
import XRender
import XUI
@testable import XUIHost

private final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    func add(_ value: String) { lock.withLock { values.append(value) } }
    var all: [String] { lock.withLock { values } }
}

private let screen = RenderSize(width: 400, height: 400)
private let sourceCenter = Point(x: 60, y: 60)
private let targetCenter = Point(x: 60, y: 260)

/// A draggable square above a drop target, both 100 wide, inside a `DragDropArea`.

@XUIActor
private struct Scene {
    let host = XUIHost(size: screen)
    let log = Log()
    let hovers = Log()
    var time = 0.0
    var menu = false
    var activation: DragActivation = .automatic
    var acceptsDrops = true
    var lastFrame: XUIFrame?

    @XUIActor
    mutating func render(advance dt: Double = 0.02) async -> XUIFrame {
        time += dt
        let log = log, hovers = hovers, menu = menu, activation = activation, accepts = acceptsDrops
        let source = Color.red.frame(width: .pt(100), height: .pt(100))
            .onTapGesture(id: "tap", label: "tap") { log.add("tap") }
            .draggable("item", activation: activation)
        let frame = await host.render(DragDropArea {
            VStack(spacing: 100) {
                if menu {
                    source.contextMenu { [ContextMenuItem("Rename") { log.add("rename") }, ContextMenuItem("Delete", role: .destructive) { log.add("delete") }] }
                } else {
                    source
                }
                Color.blue.frame(width: .pt(100), height: .pt(100))
                    .dropDestination(for: String.self, isValid: { _ in accepts }, isTargeted: { log.add($0 ? "enter" : "leave") },
                                     hovering: { hovers.add($0.map { "\($0.0) \(Int($0.1.x)),\(Int($0.1.y))" } ?? "gone") }) { items, _ in
                        log.add("drop:\(items.first ?? "")")
                        return true
                    }
            }.padding(10).frame(width: .fraction(1), height: .fraction(1), alignment: .topLeading)
        }, time: time)
        lastFrame = frame
        return frame
    }

    @XUIActor
    mutating func run(seconds: Double) async {
        let steps = Int((seconds / 0.02).rounded(.up))
        for _ in 0..<steps { _ = await render() }
    }

    @XUIActor
    mutating func point(_ phase: PointerPhase, _ p: Point) async {
        if lastFrame == nil { _ = await render() }
        _ = host.pointer(PointerEvent(phase: phase, position: RenderPoint(x: Float(p.x), y: Float(p.y)), timestamp: time), in: lastFrame!)
    }
}

@Test @XUIActor
func holdingLiftsAndReleasingOverATargetDrops() async {
    var s = Scene()
    _ = await s.render()
    await s.point(.began, sourceCenter)
    #expect(!s.host.dragDrop.isDragging)
    await s.run(seconds: 0.3)
    #expect(s.host.dragDrop.isDragging)

    await s.point(.moved, targetCenter)
    _ = await s.render()
    #expect(s.log.all == ["enter"])
    await s.point(.ended, targetCenter)
    #expect(s.log.all == ["enter", "leave", "drop:item"])
    #expect(s.log.all.contains("drop:item"))

    // The preview lands, then the drag is over.
    await s.run(seconds: 0.4)
    #expect(!s.host.dragDrop.isDragging)
}

@Test @XUIActor
func aTargetIsToldWhereADragHoversOverItUntilItIsLetGo() async {
    var s = Scene()
    _ = await s.render()
    await s.point(.began, sourceCenter)
    await s.run(seconds: 0.3)
    #expect(s.hovers.all.isEmpty)
    await s.point(.moved, Point(x: 40, y: 230))
    await s.point(.moved, targetCenter)
    #expect(s.hovers.all == ["item 30,20", "item 50,50"])
    await s.point(.ended, targetCenter)
    #expect(s.hovers.all.last == "gone")
    #expect(s.log.all.contains("drop:item"))
}

@Test @XUIActor
func movingBeforeTheHoldLeavesThePressToScrolling() async {
    var s = Scene()
    _ = await s.render()
    await s.point(.began, sourceCenter)
    await s.point(.moved, Point(x: 60, y: 160))
    await s.run(seconds: 0.4)
    #expect(!s.host.dragDrop.isDragging)
}

@Test @XUIActor
func aQuickTapStillTaps() async {
    var s = Scene()
    _ = await s.render()
    await s.point(.began, sourceCenter)
    await s.run(seconds: 0.05)
    await s.point(.ended, sourceCenter)
    #expect(s.log.all == ["tap"])
}

@Test @XUIActor
func releasingAwayFromEveryTargetSpringsBack() async {
    var s = Scene()
    _ = await s.render()
    await s.point(.began, sourceCenter)
    await s.run(seconds: 0.3)
    await s.point(.moved, Point(x: 300, y: 150))
    _ = await s.render()
    await s.point(.ended, Point(x: 300, y: 150))
    #expect(s.host.dragDrop.isDragging)
    await s.run(seconds: 1.5)
    #expect(!s.host.dragDrop.isDragging)
    #expect(s.log.all.isEmpty)
}

@Test @XUIActor
func aMovementActivationLiftsWithoutWaiting() async {
    var s = Scene()
    s.activation = .movement(8)
    _ = await s.render()
    await s.point(.began, sourceCenter)
    #expect(!s.host.dragDrop.isDragging)
    await s.point(.moved, Point(x: 60, y: 75))
    #expect(s.host.dragDrop.isDragging)
}

@Test @XUIActor
func aTargetThatRefusesTheValueIsNotTargeted() async {
    var s = Scene()
    s.acceptsDrops = false
    _ = await s.render()
    await s.point(.began, sourceCenter)
    await s.run(seconds: 0.3)
    await s.point(.moved, targetCenter)
    _ = await s.render()
    await s.point(.ended, targetCenter)
    #expect(s.log.all.isEmpty)
}

@Test @XUIActor
func liftingAndReleasingInPlaceOpensTheContextMenu() async throws {
    var s = Scene()
    s.menu = true
    _ = await s.render()
    await s.point(.began, sourceCenter)
    await s.run(seconds: 0.3)
    #expect(s.host.dragDrop.isDragging)
    await s.point(.ended, sourceCenter)
    #expect(s.host.dragDrop.isMenuOpen)

    let frame = await s.render()
    let rename = try #require(frame.layout.tapGestures.first { $0.id == "context-menu.0" })
    #expect(frame.layout.tapGestures.first { $0.id == "context-menu.1" } != nil)
    // The screen behind the menu does not take presses while it is open.
    #expect(!frame.layout.tapGestures.contains { $0.id == "tap" })
    _ = s.host.pointer(PointerEvent(phase: .began, position: RenderPoint(x: Float(rename.rect.midX), y: Float(rename.rect.midY))), in: frame)
    _ = s.host.pointer(PointerEvent(phase: .ended, position: RenderPoint(x: Float(rename.rect.midX), y: Float(rename.rect.midY))), in: frame)
    #expect(s.log.all == ["rename"])
    #expect(!s.host.dragDrop.isMenuOpen)
}

@Test @XUIActor
func aSecondaryClickOpensTheMenuAndAScrimTapClosesIt() async throws {
    var s = Scene()
    s.menu = true
    _ = await s.render()
    #expect(s.host.contextClick(at: RenderPoint(x: 60, y: 60)))
    #expect(s.host.dragDrop.isMenuOpen)
    let frame = await s.render()
    let dismiss = try #require(frame.layout.tapGestures.first { $0.id == "context-menu-dismiss" })
    let away = RenderPoint(x: Float(dismiss.rect.maxX - 5), y: Float(dismiss.rect.maxY - 5))
    _ = s.host.pointer(PointerEvent(phase: .began, position: away), in: frame)
    _ = s.host.pointer(PointerEvent(phase: .ended, position: away), in: frame)
    #expect(!s.host.dragDrop.isMenuOpen)
    #expect(s.log.all.isEmpty)
}

@Test @XUIActor
func aSecondaryClickOutsideEveryMenuViewDoesNothing() async throws {
    var s = Scene()
    s.menu = true
    _ = await s.render()
    #expect(s.host.contextClick(at: RenderPoint(x: 395, y: 395)) == false)
    // The lone draggable is in the corner; a click there is outside every menu view.
    _ = await s.render()
    #expect(!s.host.dragDrop.isMenuOpen)
}

@Test @XUIActor
func holdingALiftedViewNearTheEdgeScrollsTheList() async {
    let host = XUIHost(size: screen)
    var time = 0.0
    var frame: XUIFrame?
    func render() async {
        time += 0.02
        frame = await host.render(DragDropArea {
            LazyGrid(count: 1000, length: .fixed(50), spacing: 0) { index, size in
                Color.red.frame(width: .pt(size.width), height: .pt(size.height))
                    .onTapGesture(id: "cell.\(index)", label: "\(index)") {}
                    .draggable(index, id: index)
            }
        }, time: time)
    }
    func firstCell() -> Int {
        (frame?.layout.tapGestures.compactMap { $0.id.flatMap { $0.hasPrefix("cell.") ? Int($0.dropFirst(5)) : nil } }.min()) ?? -1
    }
    func send(_ phase: PointerPhase, _ y: Float) {
        _ = host.pointer(PointerEvent(phase: phase, position: RenderPoint(x: 100, y: y), timestamp: time), in: frame!)
    }

    await render()
    #expect(firstCell() == 0)
    send(.began, 125)
    for _ in 0..<16 { await render() }
    #expect(host.dragDrop.isDragging)

    // In the middle of the list nothing moves.
    send(.moved, 200)
    for _ in 0..<30 { await render() }
    #expect(firstCell() == 0)

    // At the bottom edge it scrolls, faster the longer and deeper it is held.
    send(.moved, 395)
    for _ in 0..<50 { await render() }
    let early = firstCell()
    #expect(early > 5)
    for _ in 0..<50 { await render() }
    #expect(firstCell() > early + 10)

    // Back to the middle: it stops.
    send(.moved, 200)
    for _ in 0..<5 { await render() }
    let stopped = firstCell()
    for _ in 0..<30 { await render() }
    #expect(firstCell() == stopped)

    // The top edge brings it back.
    send(.moved, 5)
    for _ in 0..<60 { await render() }
    #expect(firstCell() < stopped)
    send(.ended, 5)
}

@Test @XUIActor
func aClickOnAPopUpMenuOpensItUnderTheViewAndAnItemRuns() async throws {
    let host = XUIHost(size: screen)
    let log = Log()
    func render(_ time: Double) async -> XUIFrame {
        await host.render(DragDropArea {
            Color.gray.frame(width: .pt(40), height: .pt(20))
                .popUpMenu { [ContextMenuItem("One Row") { log.add("one") }, ContextMenuItem("Hide") { log.add("hide") }] }
                .padding(10).frame(width: .fraction(1), height: .fraction(1), alignment: .topLeading)
        }, time: time)
    }
    var frame = await render(0.02)
    let click = RenderPoint(x: 30, y: 20)
    _ = host.pointer(PointerEvent(phase: .began, position: click, timestamp: 0.02), in: frame)
    _ = host.pointer(PointerEvent(phase: .ended, position: click, timestamp: 0.05), in: frame)
    #expect(host.dragDrop.isMenuOpen, "a plain click opens it, with no hold")
    frame = await render(0.1)
    frame = await render(0.5)
    let hide = try #require(frame.layout.tapGestures.first { $0.id == "context-menu.1" })
    #expect(hide.rect.minY >= 30, "under the view")
    let point = RenderPoint(x: Float(hide.rect.midX), y: Float(hide.rect.midY))
    _ = host.pointer(PointerEvent(phase: .began, position: point, timestamp: 0.6), in: frame)
    _ = host.pointer(PointerEvent(phase: .ended, position: point, timestamp: 0.62), in: frame)
    #expect(log.all == ["hide"])
    #expect(!host.dragDrop.isMenuOpen)
}
