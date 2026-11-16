import Foundation

/// The physical and software modifier keys currently available to an XUI app.
/// Physical keys take priority as input arrives; software keys can be latched
/// by touch controls or another input source.
public final class KeyModifierState: @unchecked Sendable {
    public struct Snapshot: Sendable, Equatable {
        public let physical: KeyModifiers
        public let software: KeyModifiers

        public var effective: KeyModifiers { physical.union(software) }

        public init(physical: KeyModifiers, software: KeyModifiers) {
            self.physical = physical
            self.software = software
        }
    }

    private let lock = NSLock()
    private var physical: KeyModifiers = []
    private var software: KeyModifiers = []

    public init() {}

    public var snapshot: Snapshot {
        lock.withLock { Snapshot(physical: physical, software: software) }
    }

    /// Updates the keys reported as physically held by the platform.
    public func setPhysical(_ modifiers: KeyModifiers) {
        lock.withLock { physical = modifiers }
    }

    /// Replaces the latched modifiers supplied by software controls.
    public func setSoftware(_ modifiers: KeyModifiers) {
        lock.withLock { software = modifiers }
    }

    /// Changes one modifier without disturbing the others.
    public func setSoftware(_ modifier: KeyModifiers, active: Bool) {
        lock.withLock {
            if active { software.formUnion(modifier) }
            else { software.subtract(modifier) }
        }
    }

    /// A physical key press supersedes any latched software modifier.
    public func physicalKeyDown() {
        lock.withLock { software = [] }
    }

    /// Clears all sources when the app loses keyboard focus.
    public func clear() {
        lock.withLock {
            physical = []
            software = []
        }
    }
}
