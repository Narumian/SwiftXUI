import Foundation

/// Shared focus state between the renderer host and declarative XViews.
///
/// The host tracks selection separately from revealing a control after navigation.
public final class FocusStore: @unchecked Sendable {
    public var selectedID: ControlID?

    private struct ScrollTarget {
        let rect: Rect
        let viewports: [FocusViewport]
    }

    private var scrollTargets: [ControlID: ScrollTarget] = [:]

    public init(selectedID: ControlID? = nil) {
        self.selectedID = selectedID
    }

    func beginFrame() {
        scrollTargets.removeAll(keepingCapacity: true)
    }

    func recordControl(_ control: XControl, rect: Rect, viewports: [FocusViewport]) {
        guard !viewports.isEmpty else { return }
        scrollTargets[control.id] = ScrollTarget(rect: rect, viewports: viewports)
    }

    /// Call when focus moves via directional navigation. A regular render or
    /// manual scroll leaves selection alone and never calls this.
    package func selectAndReveal(_ id: ControlID) {
        guard selectedID != id else { return }
        selectedID = id
        guard let target = scrollTargets[id] else { return }
        var rect = target.rect
        for viewport in target.viewports.reversed() {
            rect = rect.offsetBy(dx: 0, dy: -viewport.reveal(rect))
        }
    }
}

struct FocusViewport {
    let rect: Rect
    let content: Rect
    let setOffset: @Sendable (Double) -> Void

    /// Returns the applied offset change so enclosing viewports can reveal
    /// the control at its new position.
    func reveal(_ control: Rect) -> Double {
        let margin = min(12, max(0, (rect.height - control.height) / 2))
        let offset = rect.minY - content.minY
        let delta: Double
        if control.minY < rect.minY + margin {
            delta = control.minY - (rect.minY + margin)
        } else if control.maxY > rect.maxY - margin {
            delta = control.maxY - (rect.maxY - margin)
        } else {
            return 0
        }
        let next = min(max(0, content.height - rect.height), max(0, offset + delta))
        if next != offset { setOffset(next) }
        return next - offset
    }
}
