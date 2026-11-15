import Foundation

/// One finished picture of RGBA pixels (opaque, rows from the top) that a view shows, drawn by something that is not the
/// interface (a GPU pass in a worker, say).
public struct PixelFrame: Sendable {
    /// Names the place that shows it: a canvas keeps one texture for each key.
    public var key: String
    /// Counts up with each new picture of the key; a canvas uploads a picture once per revision.
    public var revision: Int
    public var width: Int
    public var height: Int
    public var rgba: [UInt8]

    public init(key: String, revision: Int, width: Int, height: Int, rgba: [UInt8]) {
        self.key = key; self.revision = revision; self.width = width; self.height = height; self.rgba = rgba
    }
}

/// What a canvas that can show a `PixelFrame` offers.
public protocol PixelPreviewSink: AnyObject {
    func drawPixels(_ frame: PixelFrame, in rect: Rect)
}

/// Shows the newest picture of a source, read each time the view paints, so the layout can stay in place while the source
/// publishes new pictures. The picture is stretched to the view's frame; nothing is drawn while the source has none.
public struct PixelPreview: XView, Sendable {
    private let draw: @Sendable (Rect, RenderContext) -> Void

    public init(source: @escaping @Sendable () -> PixelFrame?) {
        draw = { rect, context in
            guard let sink = context.canvas as? PixelPreviewSink, let frame = source() else { return }
            sink.drawPixels(frame, in: rect)
        }
    }

    public var body: some XView {
        DrawLayer(draw)
    }
}
