import Foundation
import XRender
import XUI

/// The help tags of the frame on screen, drawn by XUI itself next to the pointer rather than by the platform: the platform's
/// tags wait a second, do not change while they are up, and know nothing of a modifier latched on screen or from MIDI.
///
/// - A view's `.toolTip(_:)` is shown once the pointer has rested on it for `delay`.
/// - A view's `.optionHint(_:)` is shown at once while Option is held (from the keyboard, an on-screen key or MIDI): what a
///   press does there with Option.
/// - A drag's label (`.draggable(_:label:)`) follows the pointer through the drag.
///
/// The host tells it where the pointer is (`move(to:)`) and draws it after the frame is laid out (`paint`).
public final class ToolTipStore: @unchecked Sendable {
    /// How long the pointer rests on a view before its help tag shows.
    public static let delay = 0.5
    static let fontSize = 11.0
    static let maxWidth = 300.0
    static let padding = (x: 7.0, y: 4.0)
    /// The tag sits below and to the right of the pointer, clear of the arrow.
    static let offset = (x: 12.0, y: 18.0)

    /// What is drawn, for tests and tools.
    public struct Shown: Equatable, Sendable {
        public enum Kind: Sendable { case help, option, drag }
        public let kind: Kind
        public let text: String
        /// The tag's frame.
        public let rect: Rect
    }

    private let lock = NSLock()
    private var position: Point?
    /// The tag under the pointer when it was last drawn, and when the pointer came onto it.
    private var target: ResolvedToolTip?
    private var since = 0.0
    /// A press hides the help tag until the pointer comes onto another view.
    private var pressed = false
    private var shownValue: Shown?

    public init() {}

    /// The tag drawn in the last frame.
    public var shown: Shown? { lock.withLock { shownValue } }

    /// Where the pointer is, or nil when it has left the view.
    public func move(to position: Point?) {
        lock.withLock { self.position = position }
    }

    /// A press began: the help tag goes, as a platform's does.
    public func press(at position: Point) {
        lock.withLock {
            self.position = position
            pressed = true
        }
    }

    /// Draws the tag for the pointer's place on top of everything. `time` is the frame's clock; `option` whether Option is
    /// held; `drag` the label of a drag under way.
    func paint(on canvas: any XCanvas, size: Size, toolTips: [ResolvedToolTip], time: Double, option: Bool,
               drag: (text: String, position: Point)?, menuOpen: Bool) {
        let tag = lock.withLock { () -> (kind: Shown.Kind, text: String, at: Point)? in
            if let drag { target = nil; return (.drag, drag.text, drag.position) }
            guard let position, !menuOpen else { target = nil; return nil }
            let under = Self.tag(at: position, in: toolTips)
            if under != target {
                target = under
                since = time
                pressed = false
            }
            guard let under else { return nil }
            if option, let hint = under.option { return (.option, "⌥ " + hint, position) }
            guard !pressed, !under.message.isEmpty, time - since >= Self.delay else { return nil }
            return (.help, under.message, position)
        }
        guard let tag else {
            lock.withLock { shownValue = nil }
            return
        }
        let shown = Self.draw(tag.text, kind: tag.kind, at: tag.at, on: canvas, size: size)
        lock.withLock { shownValue = shown }
    }

    /// The tag of the innermost view under `point`: the last one registered there. Help and Option hint may come from
    /// different wrappers of one view (`.toolTip(...).optionHint(...)`), so each is taken from the innermost that has it.
    public static func tag(at point: Point, in toolTips: [ResolvedToolTip]) -> ResolvedToolTip? {
        var message: (rect: Rect, text: String)?
        var option: (rect: Rect, text: String)?
        for tip in toolTips where tip.rect.contains(point) {
            if !tip.message.isEmpty { message = (tip.rect, tip.message) }
            if let hint = tip.option { option = (tip.rect, hint) }
        }
        guard let rect = option?.rect ?? message?.rect else { return nil }
        return ResolvedToolTip(rect: rect, message: message?.text ?? "", option: option?.text)
    }

    private static func draw(_ text: String, kind: Shown.Kind, at point: Point, on canvas: any XCanvas, size: Size) -> Shown {
        let lines = wrap(text, maxWidth: min(maxWidth, size.width - 16 - 2 * padding.x), canvas: canvas)
        let measured = lines.map { canvas.measureText($0, fontSize: fontSize, font: .ui) }
        let lineHeight = measured.map(\.height).max() ?? fontSize * 1.3
        let width = (measured.map(\.width).max() ?? 0) + 2 * padding.x
        let height = Double(lines.count) * lineHeight + 2 * padding.y
        // Below and right of the pointer; above or to the left where the window ends.
        var x = point.x + offset.x, y = point.y + offset.y
        if x + width > size.width - 4 { x = max(4, point.x - width - 4) }
        if y + height > size.height - 4 { y = max(4, point.y - height - 6) }
        let rect = Rect(x: x, y: y, width: width, height: height)
        let (fill, border, color): (XColorValue, XColorValue, XColorValue) = switch kind {
        case .help: (XColorValue(hex: 0x24272b).opacity(0.96), XColorValue(hex: 0x4a4f55), XColorValue(hex: 0xeaeced))
        case .option, .drag: (XColorValue(hex: 0x3a2f12).opacity(0.96), XColorValue(hex: 0xc99a2e), XColorValue(hex: 0xffd36b))
        }
        canvas.fillRoundedRect(rect, cornerRadius: 5, color: fill)
        canvas.strokeRoundedRect(rect, cornerRadius: 5, color: border, lineWidth: 1)
        for (index, line) in lines.enumerated() {
            canvas.drawText(line, in: Rect(x: x + padding.x, y: y + padding.y + Double(index) * lineHeight,
                                           width: width - 2 * padding.x, height: lineHeight),
                            fontSize: fontSize, font: .ui, color: color, alignment: .leading, outline: nil)
        }
        return Shown(kind: kind, text: text, rect: rect)
    }

    /// Lines no wider than `maxWidth`: broken at spaces where there are any, else between characters (Japanese).
    static func wrap(_ text: String, maxWidth: Double, canvas: any XCanvas) -> [String] {
        var lines: [String] = []
        for paragraph in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            var line = ""
            for character in paragraph {
                let candidate = line + String(character)
                if !line.isEmpty, canvas.measureText(candidate, fontSize: fontSize, font: .ui).width > maxWidth {
                    // Back to the last space on the line, if it has one.
                    if character != " ", let space = line.lastIndex(of: " ") {
                        lines.append(String(line[..<space]))
                        line = String(line[line.index(after: space)...]) + String(character)
                    } else {
                        lines.append(line)
                        line = character == " " ? "" : String(character)
                    }
                } else {
                    line = candidate
                }
            }
            lines.append(line)
        }
        return lines
    }
}
