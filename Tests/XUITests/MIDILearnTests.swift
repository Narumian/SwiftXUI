import Testing
@testable import XUI

private final class LearnProbe: @unchecked Sendable {
    var taps = 0
    var began = 0
    var cancelled = 0
    var cleared = 0
    var status = MIDILearnStatus.none

    func target(id: String = "t") -> MIDILearnTarget {
        MIDILearnTarget(id: id, label: id,
                        status: { self.status },
                        begin: { self.began += 1; self.status = .learning },
                        cancel: { self.cancelled += 1; if self.status == .learning { self.status = .none } },
                        clear: { self.cleared += 1; self.status = .none })
    }
}

@XUIActor
private func renderLearn(_ view: some XView, store: MIDILearnStore, canvas: RecordingCanvas = RecordingCanvas()) async -> RenderResult {
    await LayoutHost(canvas: Size(width: 300, height: 200)).environmentObject(store).render(view, into: canvas)
}

@XUIActor
private func tap(_ render: RenderResult, at point: Point, time: Double = 0) {
    var runtime = GestureRuntime()
    _ = runtime.handle(PointerInput(id: 1, phase: .began, position: point, timestamp: time), in: render)
    _ = runtime.handle(PointerInput(id: 1, phase: .ended, position: point, timestamp: time + 0.05), in: render)
}

@Test @XUIActor func learnTargetChangesNothingWhileTheModeIsOff() async {
    let probe = LearnProbe()
    let store = MIDILearnStore()
    let canvas = RecordingCanvas()
    let view = Color.black.frame(width: 100, height: 100, alignment: .topLeading)
        .onTapGesture { probe.taps += 1 }
        .midiLearnTarget(probe.target())
    let render = await renderLearn(view, store: store, canvas: canvas)
    tap(render, at: Point(x: 10, y: 10))
    #expect(probe.taps == 1)
    #expect(probe.began == 0)
    #expect(canvas.strokes.isEmpty)
}

@Test @XUIActor func tapOnATargetStartsLearningInsteadOfActing() async {
    let probe = LearnProbe()
    let store = MIDILearnStore()
    store.setActive(true)
    let view = Color.black.frame(width: 100, height: 100, alignment: .topLeading)
        .onTapGesture { probe.taps += 1 }
        .midiLearnTarget(probe.target())
    let render = await renderLearn(view, store: store)
    tap(render, at: Point(x: 10, y: 10))
    #expect(probe.taps == 0)
    #expect(probe.began == 1)
    #expect(probe.status == .learning)
    // A second tap on the one that waits stops it.
    let again = await renderLearn(view, store: store)
    tap(again, at: Point(x: 10, y: 10))
    #expect(probe.cancelled == 1)
    #expect(probe.status == .none)
}

@Test @XUIActor func overlayIsPaintedOverTheTargetOnlyInTheMode() async {
    let probe = LearnProbe()
    probe.status = .assigned("CC 7")
    let store = MIDILearnStore()
    store.setActive(true)
    let canvas = RecordingCanvas()
    let view = Color.black.frame(width: 100, height: 100, alignment: .topLeading).midiLearnTarget(probe.target())
    _ = await renderLearn(view, store: store, canvas: canvas)
    #expect(canvas.strokes.count == 1)
    #expect(canvas.labels.contains { $0.string == "CC 7" })
}

@Test @XUIActor func eachNewTargetStopsTheOneThatWaited() async {
    let first = LearnProbe(), second = LearnProbe()
    let store = MIDILearnStore()
    store.setActive(true)
    let view = HStack(spacing: 0) {
        Color.black.frame(width: 100, height: 100).midiLearnTarget(first.target(id: "a"))
        Color.black.frame(width: 100, height: 100).midiLearnTarget(second.target(id: "b"))
    }
    let render = await renderLearn(view, store: store)
    tap(render, at: Point(x: 10, y: 10))
    tap(render, at: Point(x: 150, y: 10))
    #expect(first.began == 1 && first.cancelled == 1)
    #expect(second.began == 1 && second.status == .learning)
}

@Test @XUIActor func leavingTheModeStopsTheWaitingTarget() async {
    let probe = LearnProbe()
    let store = MIDILearnStore()
    store.setActive(true)
    let view = Color.black.frame(width: 100, height: 100, alignment: .topLeading).midiLearnTarget(probe.target())
    tap(await renderLearn(view, store: store), at: Point(x: 10, y: 10))
    store.setActive(false)
    #expect(probe.status == .none)
    #expect(probe.cancelled == 1)
}

@Test @XUIActor func longPressClearsTheBinding() async {
    let probe = LearnProbe()
    probe.status = .assigned("CC 7")
    let store = MIDILearnStore()
    store.setActive(true)
    let view = Color.black.frame(width: 100, height: 100, alignment: .topLeading).midiLearnTarget(probe.target())
    let render = await renderLearn(view, store: store)
    var runtime = GestureRuntime()
    _ = runtime.handle(PointerInput(id: 1, phase: .began, position: Point(x: 10, y: 10), timestamp: 0), in: render)
    _ = runtime.handle(PointerInput(id: 1, phase: .ended, position: Point(x: 10, y: 10), timestamp: 1), in: render)
    #expect(probe.cleared == 1)
    #expect(probe.began == 0)
}

@Test @XUIActor func otherControlsStopButPassthroughAndScrollingKeepWorking() async {
    let store = MIDILearnStore()
    store.setActive(true)
    let plain = LearnProbe()
    let exit = LearnProbe()
    let view = HStack(spacing: 0) {
        Color.black.frame(width: 100, height: 100).onTapGesture { plain.taps += 1 }
        Color.black.frame(width: 100, height: 100).onTapGesture { exit.taps += 1 }.midiLearnPassthrough()
    }
    let render = await renderLearn(view, store: store)
    tap(render, at: Point(x: 10, y: 10))
    tap(render, at: Point(x: 150, y: 10))
    #expect(plain.taps == 0)
    #expect(exit.taps == 1)
}
