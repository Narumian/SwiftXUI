import Foundation

/// What a learnable view is bound to, as the overlay shows it.
public enum MIDILearnStatus: Equatable, Sendable {
    case none
    /// Bound; the text names the control (for example "CC 21 · ch 1").
    case assigned(String)
    /// Waiting for the next control the user moves.
    case learning
}

/// A view that can be bound to a MIDI control while learn mode is on. XUI knows nothing of MIDI: the
/// owner of the view says how to start and stop waiting, what it is bound to now, and how to unbind it.
public struct MIDILearnTarget: @unchecked Sendable {
    public let id: String
    public let label: String
    public let status: @Sendable () -> MIDILearnStatus
    /// Starts waiting for a control. The owner binds the first one it can use.
    public let begin: @Sendable () -> Void
    /// Stops waiting without binding.
    public let cancel: @Sendable () -> Void
    /// Removes the binding.
    public let clear: @Sendable () -> Void

    public init(id: String, label: String,
                status: @escaping @Sendable () -> MIDILearnStatus,
                begin: @escaping @Sendable () -> Void,
                cancel: @escaping @Sendable () -> Void,
                clear: @escaping @Sendable () -> Void) {
        self.id = id; self.label = label
        self.status = status; self.begin = begin; self.cancel = cancel; self.clear = clear
    }
}

/// Learn mode, shared by the host and every `.midiLearnTarget` in the tree.
///
/// While it is active the screen paints an overlay over each learnable view and takes the pointer: a tap
/// on a target starts (or stops) learning it, a long press clears its binding, and nothing else on the
/// screen reacts, except views marked `.midiLearnPassthrough()` (the mode's own button) and scrolling.
/// At most one target waits at a time. Lock-protected: the host reads it while painting.
public final class MIDILearnStore: @unchecked Sendable {
    private let lock = NSLock()
    private var active = false
    private var waiting: MIDILearnTarget?
    private var change: (@Sendable () -> Void)?
    private var accent = XColorValue(0.25, 0.6, 1)
    private var accepted: (@Sendable (MIDILearnTarget) -> Bool)?

    public init() {}

    /// Which targets the mode works on now (nil: all). The others are not drawn and do not take taps, so one store can
    /// serve two kinds of learning (a MIDI control, or a key) over the same views.
    public var filter: (@Sendable (MIDILearnTarget) -> Bool)? {
        get { lock.withLock { accepted } }
        set { lock.withLock { accepted = newValue } }
    }

    public func accepts(_ target: MIDILearnTarget) -> Bool { lock.withLock { accepted }?(target) ?? true }

    public var isActive: Bool { lock.withLock { active } }
    /// The colour of a bound target's frame.
    public var tint: XColorValue {
        get { lock.withLock { accent } }
        set { lock.withLock { accent = newValue } }
    }
    /// Called when the mode or the waiting target changes, so the host can draw again.
    public func onChange(_ handler: (@Sendable () -> Void)?) { lock.withLock { change = handler } }

    public func setActive(_ on: Bool) {
        let (previous, handler): (MIDILearnTarget?, (@Sendable () -> Void)?) = lock.withLock {
            guard active != on else { return (nil, nil) }
            active = on
            let was = waiting
            waiting = nil
            return (was, change)
        }
        previous?.cancel()
        handler?()
    }

    public func toggle() { setActive(!isActive) }

    /// A tap on a target: it waits, and any other waiting target stops; a tap on the one that waits stops it.
    public func tap(_ target: MIDILearnTarget) {
        let (previous, handler): (MIDILearnTarget?, (@Sendable () -> Void)?) = lock.withLock {
            guard active else { return (nil, nil) }
            let was = waiting
            waiting = (was?.id == target.id && target.status() == .learning) ? nil : target
            return (was, change)
        }
        previous?.cancel()
        if isWaiting(target) { target.begin() }
        handler?()
    }

    /// A long press on a target: its binding goes, and it does not wait.
    public func clear(_ target: MIDILearnTarget) {
        let (previous, handler): (MIDILearnTarget?, (@Sendable () -> Void)?) = lock.withLock {
            guard active else { return (nil, nil) }
            let was = waiting
            waiting = nil
            return (was, change)
        }
        previous?.cancel()
        target.clear()
        handler?()
    }

    private func isWaiting(_ target: MIDILearnTarget) -> Bool { lock.withLock { waiting?.id == target.id } }
}
