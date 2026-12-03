import Foundation

/// One registered action: its name for the people who see it, and the handler that takes the change back. The handler
/// answers the action that makes the change again, so the two go back and forth as undo and redo ask. It answers nil when
/// it could not be done (what it was about is gone): the action is then dropped.
public struct XUndoAction: Sendable {
    public let actionName: String
    public let handler: @Sendable () async -> XUndoAction?

    public init(actionName: String, handler: @escaping @Sendable () async -> XUndoAction?) {
        self.actionName = actionName
        self.handler = handler
    }
}

/// XUI's undo manager: Foundation's `UndoManager` in method and in names, without the platform. Whoever makes a change
/// registers the action that takes it back; `undo` performs the newest one and keeps what it answers for `redo`.
///
/// What is the same as `UndoManager`: `registerUndo`, `undo`, `redo`, `canUndo`, `canRedo`, `undoActionName`,
/// `redoActionName`, `undoMenuItemTitle`, `redoMenuItemTitle`, `levelsOfUndo`, `removeAllActions`, `isUndoing`,
/// `isRedoing`, and a checkpoint before each undo and redo. A view gets the manager of the place it stands in with
/// `@EnvironmentObject var undoManager: XUndoManager`, as SwiftUI gives `@Environment(\.undoManager)`.
///
/// What is different, and why:
/// - A handler is asynchronous (a change may have to wait for another actor, or for a frame).
/// - A handler **answers** the action that redoes it; with `UndoManager` the handler registers again while the manager is
///   undoing, and whatever is registered then is taken for the redo. That rule needs one thread: with asynchronous handlers
///   another change (a slider turned, a save that was waiting) can be registered while an undo is under way, and would be
///   filed as its redo. Here such a registration is what it is, a new action, and the undo's answer is dropped.
///   `registerUndo(_:undo:redo:)` is the form for a change that has both ways at hand.
/// - The name is given with the registration, not by a `setActionName` after it.
/// - There is no grouping by event: one registration is one step.
///
/// A manager shares nothing with any other. An application has as many as it has things edited apart (a document, a
/// window, a view that has the keyboard), and `XUndoFocus` says which of them a command reaches. A manager holds no
/// document and takes no snapshot: what an action keeps to do its work is the action's own business.
public final class XUndoManager: @unchecked Sendable {
    /// What an undo or a redo did: the action's name, and whether it could be done.
    public struct Outcome: Sendable, Equatable {
        public enum Direction: Sendable, Equatable { case undo, redo }
        public let actionName: String
        public let direction: Direction
        public let done: Bool

        public init(actionName: String, direction: Direction, done: Bool) {
            self.actionName = actionName; self.direction = direction; self.done = done
        }
    }

    private let lock = NSLock()
    private var undoStack: [XUndoAction] = []
    private var redoStack: [XUndoAction] = []
    /// Counts registrations and `removeAllActions`: an action performed across one of them has nowhere to put its answer.
    private var generation = 0
    /// The undo or redo asked for last: the next one waits for it, so actions are performed one after another.
    private var tail: Task<Void, Never>?
    private var performing: Outcome.Direction?
    private var changed: (@Sendable (XUndoManager) -> Void)?
    private var checkpoint: (@Sendable () async -> Void)?

    /// The most actions kept to undo; older ones are dropped.
    public let levelsOfUndo: Int

    public init(levelsOfUndo: Int = 50) { self.levelsOfUndo = max(1, levelsOfUndo) }

    public var canUndo: Bool { lock.withLock { !undoStack.isEmpty } }
    public var canRedo: Bool { lock.withLock { !redoStack.isEmpty } }
    /// The name of the action an undo would take back; empty when there is none.
    public var undoActionName: String { lock.withLock { undoStack.last?.actionName ?? "" } }
    public var redoActionName: String { lock.withLock { redoStack.last?.actionName ?? "" } }
    /// "Undo" with the action's name, for a menu item or a help tag.
    public var undoMenuItemTitle: String { Self.title("Undo", undoActionName) }
    public var redoMenuItemTitle: String { Self.title("Redo", redoActionName) }
    public var isUndoing: Bool { lock.withLock { performing == .undo } }
    public var isRedoing: Bool { lock.withLock { performing == .redo } }

    private static func title(_ verb: String, _ name: String) -> String { name.isEmpty ? verb : verb + " " + name }

    /// Called after every change of what can be undone or redone (on whichever thread made it).
    public var onChange: (@Sendable (XUndoManager) -> Void)? {
        get { lock.withLock { changed } }
        set { lock.withLock { changed = newValue } }
    }

    /// Run before each undo and redo, in its turn (Foundation posts `NSUndoManagerCheckpoint` there): whatever is still on
    /// its way (a change waiting to be saved) is registered here first, so that it is the action taken back.
    public var onCheckpoint: (@Sendable () async -> Void)? {
        get { lock.withLock { checkpoint } }
        set { lock.withLock { checkpoint = newValue } }
    }

    /// Registers the action that takes a change back: the newest to undo. What could be redone is gone.
    public func registerUndo(_ action: XUndoAction) {
        lock.withLock {
            undoStack.append(action)
            if undoStack.count > levelsOfUndo { undoStack.removeFirst(undoStack.count - levelsOfUndo) }
            redoStack.removeAll()
            generation += 1
        }
        notify()
    }

    /// Registers a change by the handler that takes it back, which answers the action that makes it again.
    public func registerUndo(_ actionName: String, handler: @escaping @Sendable () async -> XUndoAction?) {
        registerUndo(XUndoAction(actionName: actionName, handler: handler))
    }

    /// Registers a change that goes back and forth by two handlers: `undo` takes it back, `redo` makes it again. A handler
    /// answers false when it could not be done, and the action is then dropped.
    public func registerUndo(_ actionName: String, undo: @escaping @Sendable () async -> Bool, redo: @escaping @Sendable () async -> Bool) {
        registerUndo(.pair(actionName, undo: undo, redo: redo))
    }

    /// Forgets every action.
    public func removeAllActions() {
        lock.withLock {
            undoStack.removeAll()
            redoStack.removeAll()
            generation += 1
        }
        notify()
    }

    /// Takes the newest action back. Nil when there is none; nothing happens then.
    @discardableResult public func undo() async -> Outcome? { await step(.undo) }
    /// Makes the action taken back last again.
    @discardableResult public func redo() async -> Outcome? { await step(.redo) }

    private func step(_ direction: Outcome.Direction) async -> Outcome? {
        let task = lock.withLock { () -> Task<Outcome?, Never> in
            let previous = tail
            let task = Task { () -> Outcome? in
                await previous?.value
                return await self.perform(direction)
            }
            tail = Task { _ = await task.value }
            return task
        }
        return await task.value
    }

    private func perform(_ direction: Outcome.Direction) async -> Outcome? {
        await onCheckpoint?()
        let taken = lock.withLock { () -> (action: XUndoAction, generation: Int)? in
            guard let action = direction == .undo ? undoStack.popLast() : redoStack.popLast() else { return nil }
            performing = direction
            return (action, generation)
        }
        guard let taken else { return nil }
        notify()
        let answer = await taken.action.handler()
        lock.withLock {
            performing = nil
            // Something was registered while this action was performed: it is the newest now, and this one's way back
            // would stand on the wrong side of it.
            guard let answer, generation == taken.generation else { return }
            if direction == .undo { redoStack.append(answer) } else { undoStack.append(answer) }
        }
        notify()
        return Outcome(actionName: taken.action.actionName, direction: direction, done: answer != nil)
    }

    private func notify() {
        lock.withLock { changed }?(self)
    }
}

public extension XUndoAction {
    /// An action that goes back and forth by two handlers (`XUndoManager.registerUndo(_:undo:redo:)`).
    static func pair(_ actionName: String, undo: @escaping @Sendable () async -> Bool,
                     redo: @escaping @Sendable () async -> Bool) -> XUndoAction {
        XUndoAction(actionName: actionName) {
            guard await undo() else { return nil }
            return .pair(actionName, undo: redo, redo: undo)
        }
    }
}

/// A view's own undo manager, as a region of the layout: a press inside it aims undo and redo at that manager. One that
/// holds the focus has it for as long as it is shown, wherever the presses land.
public struct XUndoArea: Hashable, Sendable {
    public let undoManager: XUndoManager
    public let holdsFocus: Bool
    public init(_ undoManager: XUndoManager, holdsFocus: Bool = false) { self.undoManager = undoManager; self.holdsFocus = holdsFocus }
    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.undoManager === rhs.undoManager && lhs.holdsFocus == rhs.holdsFocus }
    public func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(undoManager)); hasher.combine(holdsFocus) }
}

/// A region a press may land in without moving the undo focus: the undo and redo buttons themselves.
public struct XUndoFocusKept: Hashable, Sendable {
    public init() {}
}

/// Which undo manager the undo and redo commands reach now. One per window (per host).
///
/// The window has a manager of its own, `root` (AppKit gives each window one; an application may put its document's in its
/// place). A view may have one of its own (`.undoManager(_:)`): a press inside that view aims the commands at it, and a
/// press elsewhere aims them back at the root, as the keyboard is aimed by `keyFocusArea`. The focused manager is the only
/// one reached: when it has nothing to undo, nothing is undone (the command does not fall through to the root, which
/// would take back a change the view does not show).
///
/// A view that holds the focus (`.undoManager(_:holdsFocus: true)`: a sheet, which lets nothing else be pressed while it
/// is up) has it from the frame it appears in to the frame it is gone, without a press and whatever is pressed.
public final class XUndoFocus: @unchecked Sendable {
    private let lock = NSLock()
    private var rootManager: XUndoManager
    private var focusedManager: XUndoManager?
    private var held = false

    public init(root: XUndoManager = XUndoManager()) { rootManager = root }

    /// The window's own undo manager.
    public var root: XUndoManager {
        get { lock.withLock { rootManager } }
        set { lock.withLock { rootManager = newValue } }
    }

    /// The manager of the view that has the focus, when that view has one of its own.
    public var focused: XUndoManager? { lock.withLock { focusedManager } }

    /// Whether a view that holds the focus is shown: presses do not move it then.
    public var isHeld: Bool { lock.withLock { held } }

    /// The manager undo and redo reach now.
    public var current: XUndoManager { lock.withLock { focusedManager ?? rootManager } }

    /// A press aims the commands at `undoManager` (nil: at the root), unless a view that is shown holds the focus.
    public func focus(_ undoManager: XUndoManager?) {
        lock.withLock {
            guard !held else { return }
            focusedManager = undoManager
        }
    }

    /// The undo areas of the frame just laid out. One that holds the focus takes it (the one declared last, where there
    /// are several: a sheet over a sheet); when it is gone the commands reach the root again, as they do when the view
    /// whose manager had the focus is no longer on screen.
    public func shown(_ areas: [XUndoArea]) {
        lock.withLock {
            if let holder = areas.last(where: \.holdsFocus) {
                focusedManager = holder.undoManager
                held = true
            } else if held {
                focusedManager = nil
                held = false
            } else if let focusedManager, !areas.contains(where: { $0.undoManager === focusedManager }) {
                self.focusedManager = nil
            }
        }
    }

    @discardableResult public func undo() async -> XUndoManager.Outcome? { await current.undo() }
    @discardableResult public func redo() async -> XUndoManager.Outcome? { await current.redo() }
}

public extension XView {
    /// Gives this view an undo manager of its own. Its descendants get it as `@EnvironmentObject var undoManager:
    /// XUndoManager`, and while the focus is inside the view (after a press inside it) undo and redo reach it and no other.
    /// With `holdsFocus` the view has the focus for as long as it is shown: for a sheet, whose manager the commands must
    /// reach from the moment it is up (before anything in it was pressed, and after a press on its scrim).
    func undoManager(_ undoManager: XUndoManager, holdsFocus: Bool = false) -> _EnvironmentModifier<_RegionModifier<Self>, XUndoManager> {
        region(XUndoArea(undoManager, holdsFocus: holdsFocus)).environment(undoManager)
    }

    /// A press on this view leaves the undo focus where it is. For the controls that undo and redo: they act on the
    /// manager that has the focus, wherever they stand.
    func undoFocusKept() -> _RegionModifier<Self> { region(XUndoFocusKept()) }
}
