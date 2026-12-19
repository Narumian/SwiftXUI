import Foundation

/// Identity-keyed persistent storage for declarative-tree state (`@XState`,
/// shared by both `FX` and `XView`).
///
/// Not internally synchronized. Contract: touched only from the single
/// synchronous walk that owns it — never shared across threads. `@unchecked
/// Sendable` asserts that contract; it does not enforce it.
public final class StateStore: @unchecked Sendable {
    /// Public because `@XState`'s generated peer property (in whatever
    /// module uses it) is declared with this exact type — its `value`
    /// accessor is likewise public for the generated `get`/`set` to reach.
    /// `init` stays module-private: only `box(for:default:)` ever creates one.
    /// See `box(for:default:)`'s own comment for why an app can build its own
    /// `.onReceive`-shaped modifiers on top of this same type.
    public final class Box<Value>: @unchecked Sendable {
        public var value: Value {
            didSet { if !storesQuietly { changes &+= 1; layoutChanges?.mark() } }
        }
        /// How many times it was changed so that what shows it must be laid out again.
        fileprivate var changes: UInt64 = 0
        private var storesQuietly = false
        /// Stores `newValue` without telling the host the window must be declared again. For a value that is kept
        /// current on every change but only needs to be drawn a few times a second; the caller asks for the drawing.
        public func storeWithoutRelayout(_ newValue: Value) {
            storesQuietly = true
            value = newValue
            storesQuietly = false
        }
        private let layoutChanges: LayoutChanges?
        /// Fires once, with the box's last `value`, the first time this
        /// identity goes an entire pass without being revisited — the
        /// identity-keyed equivalent of SwiftUI's `.onDisappear`, just set
        /// imperatively on the raw box (from a hand-written `_installState`)
        /// rather than through modifier syntax. Not cleared by anything
        /// other than firing — reassign it if the meaning of "removed"
        /// changes across a box's lifetime.
        public var onRemove: ((Value) -> Void)?
        fileprivate init(_ value: Value, layoutChanges: LayoutChanges?) {
            self.value = value
            self.layoutChanges = layoutChanges
        }
    }

    private var boxes: [StateIdentity: AnyObject] = [:]
    private var reachedThisPass: Set<StateIdentity> = []
    /// The subtrees being declared that are kept for later passes, innermost last (see `recordReads`).
    private var recording: [Reads] = []

    /// The state a subtree declared, and whether it asked to be laid out again next frame. While none of it changes,
    /// the subtree can be kept as it was declared; each pass that keeps it visits its state, so the state is kept too.
    package final class Reads {
        fileprivate var boxes: [(id: StateIdentity, box: _AnyRemovableBox, changes: UInt64)] = []
        fileprivate var asksForNextFrame = false
        /// What was read of outside the views (`Observed.read`), each as it was told then; a key is noted once.
        fileprivate var outside: [(key: AnyHashable, told: OutsideTold, version: UInt64)] = []
        fileprivate var noted: Set<ObjectIdentifier> = []
        fileprivate func note(_ key: AnyHashable, _ told: OutsideTold, _ version: UInt64) {
            if noted.insert(ObjectIdentifier(told)).inserted { outside.append((key, told, version)) }
        }
    }

    /// Declares `body`, noting the state it reads.
    @XUIActor
    package func recordReads<T>(_ body: @XUIActor () async -> T) async -> (T, Reads) {
        let reads = Reads()
        recording.append(reads)
        let made = await Observed.$declaring.withValue(self) { await body() }
        recording.removeLast()
        return (made, reads)
    }

    /// Whether a subtree declared with these reads would be declared the same now.
    package func stillHolds(_ reads: Reads) -> Bool {
        !reads.asksForNextFrame && reads.boxes.allSatisfy { boxes[$0.id] === $0.box && $0.box.changes == $0.changes }
            && reads.outside.allSatisfy { outside[$0.key] === $0.told && asked($0.told).version == $0.version }
    }

    /// Keeps a subtree as it was declared: its state is visited as if it had been declared again.
    package func revisit(_ reads: Reads) {
        for read in reads.boxes { reachedThisPass.insert(read.id) }
        for outer in recording {
            outer.boxes += reads.boxes
            for read in reads.outside { outer.note(read.key, read.told, read.version) }
            if reads.asksForNextFrame { outer.asksForNextFrame = true }
        }
    }

    // MARK: what is read of outside the views

    /// What was told under each key the last time it was asked, and how to ask again.
    private var outside: [AnyHashable: OutsideTold] = [:]
    /// Counts the frames: what is outside is asked once a frame, however many read it.
    private var frame: UInt64 = 0

    /// Asks what is told now, the first time in a frame.
    private func asked(_ told: OutsideTold) -> OutsideTold {
        if told.asked != frame { told.ask(); told.asked = frame }
        return told
    }

    /// Notes that whatever is being declared read what `key` names, told now by `now`. While nothing kept is being
    /// declared, nothing is noted: what is read then is read again the next time it is.
    package func noteOutside<Told: Equatable>(_ key: AnyHashable, now: @escaping () -> Told) {
        guard !recording.isEmpty else { return }
        let told: OutsideTold
        if let known = outside[key] as? OutsideTelling<Told> {
            // Whoever reads last says how to ask: the one before may be gone.
            known.now = now
            told = asked(known)
        } else {
            let first = OutsideTelling(now)
            first.asked = frame
            outside[key] = first
            told = first
        }
        for reads in recording { reads.note(key, told, told.version) }
    }

    /// Forgets what nothing kept has read for a long while.
    private func forgetOutside() {
        guard frame % 512 == 0 else { return }
        outside = outside.filter { frame - $0.value.asked < 1024 }
    }

    /// The host's presentation clock for the pass being declared (seconds).
    /// Lowering has no environment, so animatable modifiers read it here.
    public internal(set) var clock: Double = 0
    var previousFrameClock: Double?
    private var hasFrameClock = false
    /// The animation context of the subtree being declared right now. Set by
    /// `.animation(_:value:)` for its content and restored after it.
    public internal(set) var transaction = Transaction()

    private let layoutChanges: LayoutChanges?
    package var layoutRevision: UInt64 { layoutChanges?.revision ?? 0 }
    package private(set) var needsLayoutNextFrame = false

    public init() { layoutChanges = nil }

    package init(tracksLayoutChanges: Bool) {
        layoutChanges = tracksLayoutChanges ? LayoutChanges() : nil
    }

    /// A view whose declaration or placement depends on time requests another
    /// layout pass until that dependency has settled.
    public func requireLayoutNextFrame() {
        needsLayoutNextFrame = true
        for reads in recording { reads.asksForNextFrame = true }
    }

    /// A frame begins: what is outside is asked anew by whoever asks first. A host that asks before it declares or
    /// shows again (whether the screen as placed still holds) says so here; otherwise the frame begins with its clock.
    package func beginFrame() {
        frame &+= 1
        frameBegun = true
        forgetOutside()
    }
    private var frameBegun = false

    func advanceClock(to now: Double) {
        if frameBegun { frameBegun = false } else { frame &+= 1; forgetOutside() }
        previousFrameClock = hasFrameClock ? clock : nil
        hasFrameClock = true
        clock = now
    }

    /// The identity-keyed box for `id`, creating it from `make` the first
    /// time it's asked for. Public so an app can author its own `.onReceive`/
    /// `.onRemove`-shaped modifiers (typically keyed by `id.child(type:
    /// SomeModifier.self)`, the same convention `XUI`'s own modifiers
    /// use) without needing anything more from this module.
    public func box<Value>(for id: StateIdentity, default make: () -> Value) -> Box<Value> {
        reachedThisPass.insert(id)
        let box: Box<Value>
        if let existing = boxes[id] as? Box<Value> { box = existing }
        else {
            box = Box(make(), layoutChanges: layoutChanges)
            boxes[id] = box
        }
        for reads in recording { reads.boxes.append((id, box, box.changes)) }
        return box
    }

    /// The one entry point `@Stateful`-generated `_installState` calls
    /// (possibly from another module) — keyed by property name instead of
    /// by type, the addressing scheme `@XState` needs to disambiguate
    /// several properties on the same node.
    public func _xstateBox<Value>(id: StateIdentity, name: String, default make: () -> Value) -> Box<Value> {
        box(for: id.child(name: name), default: make)
    }

    /// Call once at the start of a full re-declaration pass over the tree.
    /// `now` is the host's presentation clock (`fxTime`), for animation.
    public func beginPass(now: Double = 0) {
        reachedThisPass.removeAll(keepingCapacity: true)
        advanceClock(to: now)
        needsLayoutNextFrame = false
        transaction = Transaction()
    }

    /// Call once after the pass finishes: anything not re-visited this pass
    /// is gone, so state for a node that stopped being declared (an enemy
    /// died, an aura's condition cleared) doesn't leak forever — and, before
    /// it's dropped, fires its `onRemove` if one was set.
    public func endPass() {
        let dropped = boxes.filter { !reachedThisPass.contains($0.key) }
        boxes = boxes.filter { reachedThisPass.contains($0.key) }
        for (_, box) in dropped { (box as? _AnyRemovableBox)?.fireOnRemove() }
    }
}

/// What was told of something outside the views when it was last asked. `version` counts the times it was told
/// differently from the time before.
fileprivate class OutsideTold {
    var version: UInt64 = 0
    var asked: UInt64 = 0
    func ask() {}
}

fileprivate final class OutsideTelling<Told: Equatable>: OutsideTold {
    var told: Told
    var now: () -> Told
    init(_ now: @escaping () -> Told) { self.now = now; told = now() }
    override func ask() {
        let told = now()
        if told != self.told { self.told = told; version &+= 1 }
    }
}

fileprivate final class LayoutChanges: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UInt64 = 0

    var revision: UInt64 { lock.withLock { value } }
    func mark() { lock.withLock { value &+= 1 } }
}

/// Type-erased hook so `endPass` can fire `onRemove` on a `Box<Value>` for
/// any `Value` without knowing it — `boxes` stores them as plain `AnyObject`.
fileprivate protocol _AnyRemovableBox: AnyObject {
    func fireOnRemove()
    var changes: UInt64 { get }
}

extension StateStore.Box: _AnyRemovableBox {
    fileprivate func fireOnRemove() {
        onRemove?(value)
        onRemove = nil
    }
}
