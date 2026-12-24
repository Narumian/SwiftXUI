import Foundation

/// The drawing surface XUI renders into. The core ships no implementation;
/// `XUIHost` conforms `SceneBuilder` to this, and a test double
/// conforms for unit tests.
///
/// A reference type: the layout walk hands the same instance to every leaf's
/// draw callback and expects painting to accumulate.
public protocol XCanvas: AnyObject {
    func fillRect(_ rect: Rect, color: XColorValue)
    func fillRoundedRect(_ rect: Rect, cornerRadius: Double, color: XColorValue)
    /// One colour at the top turning evenly into another at the foot.
    func fillVerticalGradient(_ rect: Rect, top: XColorValue, bottom: XColorValue)
    func strokeRoundedRect(_ rect: Rect, cornerRadius: Double, color: XColorValue, lineWidth: Double)
    func fillEllipse(in rect: Rect, color: XColorValue)
    func fillPath(_ path: Path, in rect: Rect, color: XColorValue)
    func strokePath(_ path: Path, in rect: Rect, color: XColorValue, lineWidth: Double)
    func hairlinePath(_ path: Path, in rect: Rect, color: XColorValue)
    func drawImage(_ source: ImageSource, in rect: Rect, opacity: Double)
    func drawText(
        _ string: String,
        in rect: Rect,
        fontSize: Double,
        font: TextFont,
        color: XColorValue,
        alignment: HorizontalAlignment,
        outline: TextOutline?
    )
    /// Advance width of `string` at `fontSize`, for `Text` sizing.
    func measureText(_ string: String, fontSize: Double, font: TextFont) -> Size
    func pushClip(_ rect: Rect)
    func popClip()
    /// Render-only affine transform, scoped push/pop. `.transform(_:)` uses it.
    func pushTransform(_ transform: XTransform)
    func popTransform()
}

/// Optional canvas capability for 3D laser geometry. Vertices remain in the
/// source `position4 + rgba4` Float32 layout; the renderer applies `matrix` in
/// its vertex shader and draws only the supplied contiguous ranges.
///
/// `gamma` is a display setting of the preview only: the drawn color is raised to `1 / gamma`, so a
/// dim drive level shows brighter than a screen would show it (a laser's dim light looks brighter
/// than the same value on a screen). 1 draws the values unchanged.
public protocol LaserPreviewSink: AnyObject {
    func drawLaserPreview(vertices: [Float], modes: [UInt16], shapes: [Range<Int>],
                          matrix: [Float], gamma: Float, in rect: Rect)
}

extension LaserPreviewSink {
    public func drawLaserPreview(vertices: [Float], modes: [UInt16], shapes: [Range<Int>],
                                 matrix: [Float], in rect: Rect) {
        drawLaserPreview(vertices: vertices, modes: modes, shapes: shapes, matrix: matrix, gamma: 1, in: rect)
    }
}

/// Optional scene-backed caching for primitive draws that have no per-frame
/// state or input registration. The canvas owns the representation of a draw.
package protocol StaticDrawingSink: AnyObject {
    func drawStatic(cache: inout AnyObject?, frame: Rect, drawing: () -> Void)
}

/// A canvas that can keep what a subtree painted and paint it again without walking it: the commands as made, and a
/// draw that reads live data run again as it stood among them.
package protocol PaintRecordingSink: AnyObject {
    /// Whatever the commands a subtree makes depend on besides the subtree: the same key, the same commands.
    var recordingKey: AnyHashable? { get }
    var commandCount: Int { get }
    func commands(from start: Int, to end: Int) -> AnyObject
    func append(recorded commands: AnyObject)
    func removeCommands(from count: Int)
    /// Counts a subtree painted from its record.
    func replayed()
    /// What a draw is drawn with here (transform, clip, layer), to draw it so again.
    var drawingStateToken: AnyObject { get }
    func drawing(as token: AnyObject, _ body: () -> Void)
}

public extension XCanvas {
    func fillVerticalGradient(_ rect: Rect, top: XColorValue, bottom: XColorValue) {}
    func fillRoundedRect(_ rect: Rect, cornerRadius: Double, color: XColorValue) {
        fillRect(rect, color: color)
    }
    func strokeRoundedRect(_ rect: Rect, cornerRadius: Double, color: XColorValue, lineWidth: Double) {}
    func fillEllipse(in rect: Rect, color: XColorValue) {
        fillRect(rect, color: color)
    }
    func fillPath(_ path: Path, in rect: Rect, color: XColorValue) {}
    func strokePath(_ path: Path, in rect: Rect, color: XColorValue, lineWidth: Double) {}
    func hairlinePath(_ path: Path, in rect: Rect, color: XColorValue) {
        strokePath(path, in: rect, color: color, lineWidth: 1)
    }
    func drawImage(_ source: ImageSource, in rect: Rect, opacity: Double) {}
    func measureText(_ string: String, fontSize: Double, font: TextFont) -> Size {
        Size(width: Double(string.count) * fontSize * 0.6, height: fontSize * 1.3)
    }
    func pushClip(_ rect: Rect) {}
    func popClip() {}
    func pushTransform(_ transform: XTransform) {}
    func popTransform() {}
}
