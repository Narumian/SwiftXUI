import Foundation

/// The physical and software modifier keys currently available to an XUI app.
/// Physical keys take priority as input arrives; software keys can be latched
/// by touch controls or another input source.
public final class KeyModifierState: @unchecked Sendable {
    public struct Snapshot: Sendable, Equatable {
        public let physical: KeyModifiers
        public let software: KeyModifiers
        public let revision: UInt64

        public var effective: KeyModifiers { physical.union(software) }

        public init(physical: KeyModifiers, software: KeyModifiers, revision: UInt64 = 0) {
            self.physical = physical
            self.software = software
            self.revision = revision
        }
    }

    private let lock = NSLock()
    private var physical: KeyModifiers = []
    private var software: KeyModifiers = []
    private var storedRevision: UInt64 = 0

    public init() {}

    public var snapshot: Snapshot {
        lock.withLock { Snapshot(physical: physical, software: software, revision: storedRevision) }
    }

    /// Updates the keys reported as physically held by the platform.
    public func setPhysical(_ modifiers: KeyModifiers) {
        lock.withLock {
            guard physical != modifiers else { return }
            physical = modifiers
            storedRevision &+= 1
        }
    }

    /// Replaces the latched modifiers supplied by software controls.
    public func setSoftware(_ modifiers: KeyModifiers) {
        lock.withLock {
            guard software != modifiers else { return }
            software = modifiers
            storedRevision &+= 1
        }
    }

    /// Changes one modifier without disturbing the others.
    public func setSoftware(_ modifier: KeyModifiers, active: Bool) {
        lock.withLock {
            let previous = software
            if active { software.formUnion(modifier) }
            else { software.subtract(modifier) }
            if software != previous { storedRevision &+= 1 }
        }
    }

    /// A physical key press supersedes any latched software modifier.
    @discardableResult
    public func physicalKeyDown(modifiers: KeyModifiers? = nil) -> Bool {
        lock.withLock {
            let hadSoftwareModifiers = !software.isEmpty
            let previousPhysical = physical
            software = []
            if let modifiers { physical = modifiers }
            if hadSoftwareModifiers || physical != previousPhysical { storedRevision &+= 1 }
            return hadSoftwareModifiers
        }
    }

    /// Clears all sources when the app loses keyboard focus.
    public func clear() {
        lock.withLock {
            guard !physical.isEmpty || !software.isEmpty else { return }
            physical = []
            software = []
            storedRevision &+= 1
        }
    }
}
