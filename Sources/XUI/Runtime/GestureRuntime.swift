import Foundation

/// A resolved drag target after layout.
public struct ResolvedDragGesture: @unchecked Sendable {
    public let rect: Rect
    public let minimumDistance: Double
    let axis: Axis?

    private let changedAction: (@Sendable (DragGestureValue) -> Void)?
    private let endedAction: (@Sendable (DragGestureValue) -> Void)?

    init(rect: Rect, gesture: DragGesture) {
        self.rect = rect
        self.minimumDistance = gesture.minimumDistance
        self.axis = gesture.axis
        self.changedAction = gesture._changedAction
        self.endedAction = gesture._endedAction
    }

    func performChanged(_ value: DragGestureValue) {
        changedAction?(value)
    }

    func performEnded(_ value: DragGestureValue) {
        endedAction?(value)
    }
}

/// The minimal state machine for active tap/drag/long-press sequences, one per pointer.
///
/// This intentionally handles one pointer at a time. Pointer capture begins
/// when a pointer-down hits a tap or drag region and remains with that
/// sequence until ended or cancelled. Tap and drag compete for the same
/// sequence: a recognized drag suppresses the tap.
public struct GestureRuntime: Sendable {
    private struct ActiveSequence: @unchecked Sendable {
        let pointerID: Int
        let startLocation: Point
        let tap: ResolvedTapGesture?
        var drag: ResolvedDragGesture?
        var directionalCandidates: [ResolvedDragGesture]?
        let longPress: ResolvedLongPressGesture?
        let press: ResolvedPressGesture?
        let startTime: Double
        var tapEligible: Bool
        var dragStarted: Bool
    }

    private let tapSlop: Double
    private var activeSequences: [Int: ActiveSequence] = [:]

    public init(tapSlop: Double = 10) {
        self.tapSlop = max(0, tapSlop)
    }

    /// Feeds one normalized pointer sample to the drag recognizer.
    /// Returns `true` when the sample belongs to an active or newly captured
    /// drag region.
    @discardableResult
    public mutating func handle(
        _ input: PointerInput,
        in render: RenderResult
    ) -> Bool {
        switch input.phase {
        case .began:
            guard activeSequences[input.id] == nil else { return false }
            let tap = render.tapGestures.first(where: { $0.rect.contains(input.position) })
            let drag = render.dragGestures.first(where: { $0.rect.contains(input.position) })
            let directionalCandidates = drag?.axis == nil ? nil
                : render.dragGestures.filter { $0.rect.contains(input.position) }
            let longPress = render.longPressGestures.first(where: { $0.rect.contains(input.position) })
            let press = render.pressGestures.first(where: { $0.rect.contains(input.position) })
            guard tap != nil || drag != nil || longPress != nil || press != nil else {
                return false
            }
            let active = ActiveSequence(
                pointerID: input.id,
                startLocation: input.position,
                tap: tap,
                drag: drag,
                directionalCandidates: directionalCandidates,
                longPress: longPress,
                press: press,
                startTime: input.timestamp,
                tapEligible: true,
                dragStarted: drag?.axis == nil && drag?.minimumDistance == 0
            )
            activeSequences[input.id] = active
            press?.performPressed()
            // A drag with no minimum distance begins at touch-down: tell it so right away, with no movement yet,
            // so a press can be shown before the finger moves or lifts.
            if let drag, active.dragStarted {
                drag.performChanged(makeValue(input: input, startLocation: input.position))
            }
            return true

        case .moved:
            guard var active = activeSequences[input.id] else {
                return false
            }

            let distance = distance(from: active.startLocation, to: input.position)
            if distance > tapSlop {
                active.tapEligible = false
            }
            if let candidates = active.directionalCandidates, let first = candidates.first,
               distance >= max(1, first.minimumDistance) {
                let x = abs(input.position.x - active.startLocation.x)
                let y = abs(input.position.y - active.startLocation.y)
                let axis: Axis = x > y ? .horizontal : .vertical
                active.drag = candidates.first { $0.axis == nil || $0.axis == axis }
                active.directionalCandidates = nil
                active.tapEligible = false
            }
            if active.directionalCandidates == nil, let drag = active.drag,
               !active.dragStarted, distance >= drag.minimumDistance {
                active.dragStarted = true
            }
            activeSequences[input.id] = active
            if active.dragStarted, let drag = active.drag {
                drag.performChanged(
                    makeValue(input: input, startLocation: active.startLocation)
                )
            }
            return true

        case .ended:
            guard let active = activeSequences.removeValue(forKey: input.id) else {
                return false
            }
            let value = makeValue(input: input, startLocation: active.startLocation)
            active.press?.performReleased()
            if active.dragStarted, let drag = active.drag {
                drag.performEnded(value)
            } else if active.tapEligible, let longPress = active.longPress,
                      input.timestamp - active.startTime >= longPress.minimumDuration,
                      input.timestamp > active.startTime {
                longPress.perform()
            } else if active.tapEligible, let tap = active.tap {
                tap.perform()
            }
            return true

        case .cancelled:
            guard let active = activeSequences.removeValue(forKey: input.id) else {
                return false
            }
            active.press?.performCancelled()
            return true
        }
    }

    /// Drops the active sequence without finishing it: the pointer now belongs to something else
    /// (a lifted drag). Nothing is performed but the press's cancellation, as with `.cancelled`.
    public mutating func cancel(pointerID: Int) {
        guard let active = activeSequences.removeValue(forKey: pointerID) else { return }
        active.press?.performCancelled()
    }

    /// Ends the active sequence, if any, as cancelled: the app lost focus or the view is going away. A held
    /// press is told, so whatever it started can stop.
    public mutating func cancelAll() {
        let active = activeSequences.values.sorted { $0.pointerID < $1.pointerID }
        activeSequences.removeAll(keepingCapacity: true)
        active.forEach { $0.press?.performCancelled() }
    }

    private func makeValue(
        input: PointerInput,
        startLocation: Point
    ) -> DragGestureValue {
        DragGestureValue(
            time: input.timestamp,
            location: input.position,
            startLocation: startLocation,
            translation: Point(
                x: input.position.x - startLocation.x,
                y: input.position.y - startLocation.y
            )
        )
    }

    private func distance(from start: Point, to end: Point) -> Double {
        let dx = end.x - start.x
        let dy = end.y - start.y
        return (dx * dx + dy * dy).squareRoot()
    }
}
