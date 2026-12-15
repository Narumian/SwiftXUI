import Foundation
import XRender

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

/// One finished picture that is already a texture on the renderer's GPU: a worker drew it there and nothing was copied. A
/// worker that draws every frame takes turns over a few textures (`slot`), and a new one is named here only once it is complete.
public struct GPUTextureFrame: Sendable {
    /// Names the place that shows it: a canvas keeps one texture id for each key and slot.
    public var key: String
    public var slot: Int
    /// Counts up each time the texture is drawn anew, so whoever shows it knows its contents changed though it is the same texture.
    public var revision: Int
    public var width: Int
    public var height: Int
    public var texture: any XExternalTexture
    /// The part of the texture shown, in fractions of its width and height from its top left; nil shows all of it. Pictures
    /// that share one texture each name their own part.
    public var part: Rect?

    public init(key: String, slot: Int, revision: Int, width: Int, height: Int, texture: any XExternalTexture, part: Rect? = nil) {
        self.key = key; self.slot = slot; self.revision = revision; self.width = width; self.height = height; self.texture = texture
        self.part = part
    }
}

/// What a canvas that can show a `GPUTextureFrame` offers.
public protocol GPUTexturePreviewSink: AnyObject {
    func drawGPUTexture(_ frame: GPUTextureFrame, in rect: Rect)
}

/// Shows the newest picture of a worker that renders on the GPU, read each time the view paints. Like `PixelPreview`, but the
/// picture never passes through the CPU: the view only names the texture, and the UI thread does no more than that.
public struct GPUTexturePreview: XView, Sendable {
    private let draw: @Sendable (Rect, RenderContext) -> Void

    public init(source: @escaping @Sendable () -> GPUTextureFrame?) {
        draw = { rect, context in
            guard let sink = context.canvas as? GPUTexturePreviewSink, let frame = source() else { return }
            sink.drawGPUTexture(frame, in: rect)
        }
    }

    public var body: some XView {
        DrawLayer(draw)
    }
}
