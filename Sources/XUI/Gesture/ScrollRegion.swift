import Foundation

/// A region that scrolls from wheel and trackpad input, resolved after layout.
///
/// `action` takes how far the content should move under the pointer along `axis`, in points: the same
/// sign as a drag's translation, so a positive value moves the content down (or right), toward the start.
/// The platform's own "natural scrolling" setting is already folded into the delta it hands over.
public struct ResolvedScrollRegion: @unchecked Sendable {
    public let rect: Rect
    public let axis: Axis
    private let action: @Sendable (Double) -> Void

    init(rect: Rect, axis: Axis, action: @escaping @Sendable (Double) -> Void) {
        self.rect = rect
        self.axis = axis
        self.action = action
    }

    func perform(_ delta: Double) { action(delta) }
}

extension RenderResult {
    /// Scrolls the innermost region under `point` along the dominant axis of `delta` (x, y in points of content
    /// movement). Returns whether a region took it, so the caller knows to draw again.
    @discardableResult
    public func scroll(at point: Point, by delta: Point) -> Bool {
        let axis: Axis = abs(delta.y) >= abs(delta.x) ? .vertical : .horizontal
        let amount = axis == .vertical ? delta.y : delta.x
        guard amount != 0 else { return false }
        // Regions are recorded after their children, so the first match is the innermost.
        for region in scrollRegions where region.axis == axis && region.rect.contains(point) {
            region.perform(amount)
            return true
        }
        return false
    }
}
