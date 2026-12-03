import Foundation
import Testing
import XRender
import XUI
@testable import XUIHost

/// A value two undo managers can change, with the actions that take a change back.
private final class Number: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = 0
    var value: Int { lock.withLock { stored } }
    private func put(_ next: Int) { lock.withLock { stored = next } }

    /// Sets the value, and registers with `undoManager` what puts the old one back.
    func set(_ next: Int, name: String, in undoManager: XUndoManager) {
        let old = value
        put(next)
        undoManager.registerUndo(name, undo: { self.put(old); return true }, redo: { self.put(next); return true })
    }
}

private typealias Outcome = XUndoManager.Outcome

@Test func anUndoManagerTakesItsActionsBackAndMakesThemAgainInOrder() async {
    let manager = XUndoManager()
    let number = Number()
    #expect(!manager.canUndo && !manager.canRedo && manager.undoActionName == "" && manager.undoMenuItemTitle == "Undo")
    number.set(1, name: "One", in: manager)
    number.set(2, name: "Two", in: manager)
    #expect(manager.canUndo && !manager.canRedo)
    #expect(manager.undoActionName == "Two" && manager.undoMenuItemTitle == "Undo Two" && manager.redoMenuItemTitle == "Redo")

    #expect(await manager.undo() == Outcome(actionName: "Two", direction: .undo, done: true))
    #expect(number.value == 1)
    #expect(manager.undoActionName == "One" && manager.redoActionName == "Two" && manager.redoMenuItemTitle == "Redo Two")
    #expect(await manager.undo()?.actionName == "One")
    #expect(number.value == 0)
    #expect(await manager.undo() == nil, "nothing is left, and nothing happens")
    #expect(number.value == 0)

    #expect(await manager.redo() == Outcome(actionName: "One", direction: .redo, done: true))
    #expect(await manager.redo()?.actionName == "Two")
    #expect(number.value == 2)
    #expect(await manager.redo() == nil)

    // A new registration ends what could be redone.
    await manager.undo()
    number.set(5, name: "Five", in: manager)
    #expect(manager.undoActionName == "Five" && !manager.canRedo)
    await manager.undo()
    #expect(number.value == 1)
}

@Test func anUndoManagerKeepsNoMoreThanItsLevelsOfUndoAndDropsAnActionThatCannotBeDone() async {
    let manager = XUndoManager(levelsOfUndo: 3)
    let number = Number()
    for value in 1...5 { number.set(value, name: "\(value)", in: manager) }
    var names: [String] = []
    while let outcome = await manager.undo() { names.append(outcome.actionName) }
    #expect(names == ["5", "4", "3"])
    #expect(number.value == 2)

    // What the action was about is gone: its handler answers nil, it is dropped, and nothing is left to redo.
    manager.removeAllActions()
    #expect(!manager.canRedo)
    manager.registerUndo("Gone") { nil }
    #expect(await manager.undo() == Outcome(actionName: "Gone", direction: .undo, done: false))
    #expect(!manager.canUndo && !manager.canRedo)
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set(_ next: Bool) { lock.withLock { value = next } }
}

@Test func theCheckpointBeforeAnUndoRegistersWhatIsStillOnItsWay() async {
    let manager = XUndoManager()
    let number = Number()
    number.set(1, name: "One", in: manager)
    // A change that waits to be saved is registered at the checkpoint, and is the action taken back.
    let waiting = Flag()
    waiting.set(true)
    manager.onCheckpoint = {
        guard waiting.isSet else { return }
        waiting.set(false)
        number.set(2, name: "Two", in: manager)
    }
    #expect(await manager.undo()?.actionName == "Two")
    #expect(number.value == 1)
}

@Test func whatIsRegisteredWhileAnUndoIsUnderWayIsANewActionAndNotItsRedo() async {
    // With Foundation's UndoManager a registration made while undoing is taken for the redo. A handler here is
    // asynchronous, so another change can come in meanwhile: it stays the newest action, and the undo's own way back,
    // which would stand on the wrong side of it, is dropped.
    let manager = XUndoManager()
    let undoing = Flag()
    manager.registerUndo("Slow") {
        undoing.set(manager.isUndoing)
        manager.registerUndo("Meanwhile") { nil }
        return XUndoAction(actionName: "Slow") { nil }
    }
    await manager.undo()
    #expect(undoing.isSet)
    #expect(!manager.isUndoing)
    #expect(manager.undoActionName == "Meanwhile" && !manager.canRedo)
}

@Test func undoManagersShareNothingAndSayWhenTheyChange() async {
    let first = XUndoManager(), second = XUndoManager()
    let changes = Number()
    first.onChange = { _ in changes.set(changes.value + 1, name: "", in: XUndoManager()) }
    let a = Number(), b = Number()
    a.set(1, name: "A", in: first)
    b.set(1, name: "B", in: second)
    #expect(changes.value == 1)
    await first.undo()
    #expect(changes.value >= 2)
    #expect(a.value == 0 && b.value == 1)
    #expect(second.undoActionName == "B" && !second.canRedo)
    #expect(first.redoActionName == "A")
}

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var managers: [String: XUndoManager] = [:]
    func note(_ place: String, _ manager: XUndoManager) { lock.withLock { managers[place] = manager } }
    subscript(place: String) -> XUndoManager? { lock.withLock { managers[place] } }
}

/// A view that asks for the undo manager of the place it stands in, as a SwiftUI view reads `@Environment(\.undoManager)`.
private struct Probe: XView {
    @EnvironmentObject var undoManager: XUndoManager
    let place: String
    let seen: Seen
    let shade: Double
    let side: Double

    var body: some XView {
        seen.note(place, undoManager)
        return Color(red: shade, green: shade, blue: shade).frame(width: side, height: side)
    }
}

@XUIActor
private func render(_ host: XUIHost, panel: XUndoManager?, inner: XUndoManager? = nil, seen: Seen = Seen()) async -> XUIFrame {
    await host.render(
        HStack(spacing: 0) {
            Probe(place: "window", seen: seen, shade: 0.1, side: 100)                      // the window's own
            if let panel {
                ZStack {
                    Probe(place: "panel", seen: seen, shade: 0.2, side: 100)
                    if let inner {
                        Probe(place: "inner", seen: seen, shade: 0.3, side: 40).undoManager(inner)
                    }
                }.undoManager(panel)
            }
            Color(red: 0.4, green: 0.4, blue: 0.4).frame(width: 50, height: 100).undoFocusKept()   // the undo button
        }, time: 0)
}

@XUIActor private func press(_ host: XUIHost, x: Float, y: Float = 50, in frame: XUIFrame) {
    _ = host.pointer(PointerEvent(phase: .began, position: RenderPoint(x: x, y: y)), in: frame)
    _ = host.pointer(PointerEvent(phase: .ended, position: RenderPoint(x: x, y: y)), in: frame)
}

@Test @XUIActor
func aViewGetsTheUndoManagerOfThePlaceItStandsIn() async {
    let host = XUIHost(size: RenderSize(width: 250, height: 100))
    let document = XUndoManager(), panel = XUndoManager(), inner = XUndoManager()
    host.undoManager = document                           // the application's own in place of the window's
    let seen = Seen()
    _ = await render(host, panel: panel, inner: inner, seen: seen)
    #expect(seen["window"] === document)
    #expect(seen["panel"] === panel)
    #expect(seen["inner"] === inner)
}

@Test @XUIActor
func aPressInsideAViewWithAnUndoManagerOfItsOwnAimsUndoAtItAndNoOther() async {
    let host = XUIHost(size: RenderSize(width: 250, height: 100))
    let root = host.undoManager, panel = XUndoManager()   // a window has a manager of its own from the start
    let document = Number(), setting = Number()
    document.set(1, name: "Document", in: root)
    setting.set(1, name: "Setting", in: panel)
    let frame = await render(host, panel: panel)
    #expect(host.undoFocus.current === root)

    press(host, x: 150, in: frame)
    #expect(host.undoFocus.current === panel)
    #expect(await host.undoFocus.undo()?.actionName == "Setting")
    #expect(setting.value == 0 && document.value == 1)

    // The focused manager has nothing left: nothing is undone. The command does not fall through to the window's.
    #expect(await host.undoFocus.undo() == nil)
    #expect(document.value == 1)

    // The undo button is pressed without the focus leaving the panel; a press on the rest of the window takes it back.
    press(host, x: 225, in: frame)
    #expect(host.undoFocus.current === panel)
    #expect(await host.undoFocus.redo()?.actionName == "Setting")
    press(host, x: 50, in: frame)
    #expect(host.undoFocus.current === root)
    #expect(await host.undoFocus.undo()?.actionName == "Document")
    #expect(document.value == 0 && setting.value == 1)
}

@Test @XUIActor
func theInnermostUndoManagerUnderThePressHasTheFocusAndAViewThatIsGoneLosesIt() async {
    let host = XUIHost(size: RenderSize(width: 250, height: 100))
    let panel = XUndoManager(), inner = XUndoManager()
    let frame = await render(host, panel: panel, inner: inner)
    press(host, x: 150, in: frame)                       // the middle of the panel is the inner view
    #expect(host.undoFocus.current === inner)
    press(host, x: 110, y: 10, in: frame)                // the panel beside it
    #expect(host.undoFocus.current === panel)

    _ = await render(host, panel: nil)                   // the panel is closed
    #expect(host.undoFocus.focused == nil)
    #expect(host.undoFocus.current === host.undoManager)
}

@Test @XUIActor
func twoWindowsHaveTwoUndoManagers() async {
    let first = XUIHost(size: RenderSize(width: 250, height: 100)), second = XUIHost(size: RenderSize(width: 250, height: 100))
    #expect(first.undoManager !== second.undoManager)
    let a = Number(), b = Number()
    a.set(1, name: "A", in: first.undoManager)
    b.set(1, name: "B", in: second.undoManager)
    #expect(await first.undoFocus.undo()?.actionName == "A")
    #expect(a.value == 0 && b.value == 1)
    #expect(second.undoManager.canUndo && !second.undoManager.canRedo)
}

/// A sheet's undo manager has the focus from the frame the sheet is up to the frame it is gone: nothing in it has to be
/// pressed first, and a press outside it (on its scrim) does not hand the commands to what lies under it.
@Test @XUIActor
func aViewThatHoldsTheUndoFocusHasItWhileItIsShown() async {
    let host = XUIHost(size: RenderSize(width: 250, height: 100))
    let sheet = XUndoManager()
    @XUIActor func render(sheetShown: Bool) async -> XUIFrame {
        await host.render(
            HStack(spacing: 0) {
                Color(red: 0.1, green: 0.1, blue: 0.1).frame(width: 100, height: 100)
                if sheetShown {
                    Color(red: 0.2, green: 0.2, blue: 0.2).frame(width: 100, height: 100).undoManager(sheet, holdsFocus: true)
                }
            }, time: 0)
    }
    var frame = await render(sheetShown: false)
    #expect(host.undoFocus.current === host.undoManager)

    frame = await render(sheetShown: true)
    #expect(host.undoFocus.current === sheet, "without a press")
    #expect(host.undoFocus.isHeld)
    press(host, x: 50, in: frame)                        // outside the sheet
    #expect(host.undoFocus.current === sheet)

    _ = await render(sheetShown: false)
    #expect(host.undoFocus.focused == nil && !host.undoFocus.isHeld)
    #expect(host.undoFocus.current === host.undoManager)
}
