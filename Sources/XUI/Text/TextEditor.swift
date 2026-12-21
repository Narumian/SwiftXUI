import Foundation

/// Text of several lines: a comment, a note. Words wrap at the field's width, and a word longer than a line (or text
/// written without spaces, as Japanese is) breaks where the line ends.
///
/// Return starts a new line and ⌘Return is done (`onSubmit`). The field is `lines.lowerBound` lines high when empty and
/// grows with what is written up to `lines.upperBound`, then scrolls to keep the caret in view. Editing, the caret,
/// selection and input-method composition are the same as a `TextField`'s, through the same `TextFocusStore`.
public struct TextEditor: XView, _PrimitiveXView {
    public typealias Body = Never

    let placeholder: String
    let text: Binding<String>
    let id: String
    let lines: ClosedRange<Int>
    let style: TextFieldStyle
    let onSubmit: (@Sendable () -> Void)?

    public init(
        _ placeholder: String = "",
        text: Binding<String>,
        id: String,
        lines: ClosedRange<Int> = 3...8,
        style: TextFieldStyle = TextFieldStyle(),
        onSubmit: (@Sendable () -> Void)? = nil
    ) {
        self.placeholder = placeholder
        self.text = text
        self.id = id
        self.lines = max(1, lines.lowerBound)...max(1, lines.upperBound)
        self.style = style
        self.onSubmit = onSubmit
    }

    @XUIActor
    func _lower(id stateID: StateIdentity, store: StateStore) async -> [LayoutNode] {
        let runtime = store.box(for: stateID.child(type: TextEditorRuntime.self)) { TextEditorRuntime() }.value
        let (placeholder, text, fieldID, style, onSubmit) = (placeholder, text, id, style, onSubmit)
        let focusStore = _EnvironmentObjectContext.currentOrEmpty.object(TextFocusStore.self)

        let node = LayoutNode(layout: TextEditorLayout(runtime: runtime, text: text.wrappedValue, lines: lines, style: style))
        node.control = XControl(id: ControlID(rawValue: fieldID), label: placeholder.isEmpty ? fieldID : placeholder)
        node.tapGesture = { [weak focusStore] in
            runtime.focusAtEnd(text: text.wrappedValue)
            focusStore?.focus(fieldID)
        }
        node.tapGestureID = fieldID
        node.tapGestureLabel = placeholder.isEmpty ? fieldID : placeholder
        node.dragGesture = DragGesture(minimumDistance: 0)
            .onChanged { [weak focusStore] value in
                focusStore?.focus(fieldID)
                runtime.pointer(value, text: text.wrappedValue)
            }
            .onEnded { _ in runtime.endPointer() }

        let handler: @Sendable (TextInputEvent) -> Void = { event in
            switch event {
            case .submit:
                // Return is a new line here.
                if let changed = runtime.handle(.insert("\n"), current: text.wrappedValue), changed != text.wrappedValue { text.wrappedValue = changed }
            case .commit:
                onSubmit?()
                focusStore?.blur()
            case .cancel:
                focusStore?.blur()
            default:
                if let changed = runtime.handle(event, current: text.wrappedValue), changed != text.wrappedValue { text.wrappedValue = changed }
            }
        }
        node.draw = { rect, context in
            focusStore?.record(
                id: fieldID, rect: rect, kind: .text, returnKey: .done,
                selectedText: { runtime.selectedText(current: text.wrappedValue) }, handler: handler
            )
            runtime.draw(rect: rect, context: context, text: text.wrappedValue, placeholder: placeholder,
                         focused: focusStore?.isFocused(fieldID) ?? false, style: style)
        }
        return [node]
    }
}

/// As high as the lines the text wraps to at the width offered, within the editor's lines.
struct TextEditorLayout: NodeLayout {
    let runtime: TextEditorRuntime
    let text: String
    let lines: ClosedRange<Int>
    let style: TextFieldStyle

    func sizeThatFits(_ proposal: ProposedSize, _ children: [LayoutNode], _ context: LayoutContext) -> Size {
        let width = proposal.width ?? 200
        let inner = max(1, width - style.horizontalPadding * 2)
        let count = runtime.wrap(text, width: inner, style: style, measure: context.environment.measureText).count
        let shown = min(max(count, lines.lowerBound), lines.upperBound)
        return Size(width: width, height: Double(shown) * style.fontSize * 1.3 + style.verticalPadding * 2)
    }

    func placeChildren(in rect: Rect, _ children: [LayoutNode], _ context: LayoutContext) {}
}

/// Where text of several lines breaks to fit a width.
enum TextWrap {
    /// The lines, as character ranges: a new line ends one (and is in none), a line that is full ends after its last
    /// space, or after its last character that fits when it has none.
    static func lines(_ characters: [Character], width: Double, fontSize: Double, font: TextFont, measure: TextMeasurer) -> [Range<Int>] {
        var lines: [Range<Int>] = []
        var start = 0
        var index = 0
        while index <= characters.count {
            if index == characters.count || characters[index] == "\n" {
                lines.append(start..<index)
                start = index + 1
                index += 1
                continue
            }
            let width_ = measure(String(characters[start...index]), fontSize, font).width
            if width_ > width, index > start {
                // Break after the last space on the line; with none, before this character.
                var cut = index
                // A space that does not fit hangs at the end of the line; else the line ends after its last space.
                if characters[index] == " " { cut = index + 1 }
                else if let space = characters[start..<index].lastIndex(where: { $0 == " " }), space > start { cut = space + 1 }
                lines.append(start..<cut)
                start = cut
                index = cut
                continue
            }
            index += 1
        }
        return lines.isEmpty ? [0..<0] : lines
    }

    /// The line `offset` is on: at a break, the line that starts there.
    static func line(of offset: Int, in lines: [Range<Int>]) -> Int {
        for (number, line) in lines.enumerated() where offset >= line.lowerBound && offset <= line.upperBound {
            if offset == line.upperBound, number + 1 < lines.count, lines[number + 1].lowerBound == offset { return number + 1 }
            return number
        }
        return max(0, lines.count - 1)
    }
}

/// What one editor keeps from frame to frame: the editing, the lines as last laid out, the scroll, the caret's blink.
final class TextEditorRuntime: @unchecked Sendable {
    private let lock = NSLock()
    private var editing = TextEditing(multiline: true)
    private var wrapped: (text: String, width: Double, size: Double, lines: [Range<Int>])?
    private var scrollY = 0.0
    private var origin = Point(x: 0, y: 0)
    private var blinkOrigin = 0.0
    private var seenRevision = -1
    private var pointerAnchor: Int?
    private var lastPress: (time: Double, offset: Int)?
    private var fontSize = 13.0
    private var font = TextFont.ui
    private var measure: TextMeasurer?
    /// The across of the caret kept while moving up and down, so a short line on the way does not pull it left.
    private var goal: Double?

    func handle(_ event: TextInputEvent, current: String) -> String? {
        lock.withLock {
            editing.reconcile(with: current)
            if case .move(let move, let extend) = event, let lines = wrapped?.lines, let measure {
                let line = TextWrap.line(of: editing.caret, in: lines)
                switch move {
                case .up, .down:
                    let x = goal ?? x(of: editing.caret, on: lines[line], measure)
                    let to = move == .up ? line - 1 : line + 1
                    let target = to < 0 ? 0 : to >= lines.count ? editing.count : offset(at: x, on: lines[to], measure)
                    editing.moveCaret(to: target, extend: extend)
                    goal = x
                    return nil
                case .lineStart: editing.moveCaret(to: lines[line].lowerBound, extend: extend); goal = nil; return nil
                case .lineEnd: editing.moveCaret(to: lines[line].upperBound, extend: extend); goal = nil; return nil
                default: break
                }
            }
            goal = nil
            return editing.apply(event) ? editing.text : nil
        }
    }

    /// The lines `text` wraps to, worked out again only when the text, the width or the letters change.
    func wrap(_ text: String, width: Double, style: TextFieldStyle, measure: TextMeasurer) -> [Range<Int>] {
        lock.withLock { wrapping(text, width: width, style: style, measure: measure) }
    }
    private func wrapping(_ text: String, width: Double, style: TextFieldStyle, measure: TextMeasurer) -> [Range<Int>] {
        if let wrapped, wrapped.text == text, wrapped.width == width, wrapped.size == style.fontSize { return wrapped.lines }
        let lines = TextWrap.lines(Array(text), width: width, fontSize: style.fontSize, font: style.font, measure: measure)
        wrapped = (text, width, style.fontSize, lines)
        return lines
    }

    func selectedText(current: String) -> String? {
        lock.withLock {
            editing.reconcile(with: current)
            return editing.selection.map { editing.substring($0) }
        }
    }

    func focusAtEnd(text: String) {
        lock.withLock {
            editing.reconcile(with: text)
            editing.place(caret: editing.count)
        }
    }

    private func x(of offset: Int, on line: Range<Int>, _ measure: TextMeasurer) -> Double {
        offset <= line.lowerBound ? 0 : measure(editing.substring(line.lowerBound..<min(offset, line.upperBound)), fontSize, font).width
    }

    private func offset(at x: Double, on line: Range<Int>, _ measure: TextMeasurer) -> Int {
        guard x > 0, !line.isEmpty else { return line.lowerBound }
        var low = line.lowerBound, high = line.upperBound
        if self.x(of: high, on: line, measure) <= x { return high }
        while high - low > 1 {
            let mid = (low + high) / 2
            if self.x(of: mid, on: line, measure) <= x { low = mid } else { high = mid }
        }
        return x - self.x(of: low, on: line, measure) < self.x(of: high, on: line, measure) - x ? low : high
    }

    func pointer(_ value: DragGestureValue, text: String) {
        lock.withLock {
            editing.reconcile(with: text)
            guard let lines = wrapped?.lines, let measure else { return }
            let height = fontSize * 1.3
            let number = min(max(0, Int(((value.location.y - origin.y + scrollY) / height).rounded(.down))), lines.count - 1)
            let offset = self.offset(at: value.location.x - origin.x, on: lines[number], measure)
            goal = nil
            if value.translation == .zero {
                let doubled = value.time > 0 && lastPress.map { value.time - $0.time < 0.35 && abs($0.offset - offset) <= 1 } == true
                if doubled {
                    editing.selectWord(at: offset)
                    pointerAnchor = nil
                    lastPress = nil
                } else {
                    editing.place(caret: offset)
                    pointerAnchor = editing.caret
                    lastPress = (value.time, offset)
                }
            } else if let anchor = pointerAnchor {
                editing.select(from: anchor, to: offset)
            }
        }
    }

    func endPointer() { lock.withLock { pointerAnchor = nil } }

    func draw(rect: Rect, context: RenderContext, text: String, placeholder: String, focused: Bool, style: TextFieldStyle) {
        let canvas = context.canvas, measure = context.environment.measureText, time = context.environment.fxTime
        let colors = style.colors(context.environment.palette)
        let height = style.fontSize * 1.3
        let inner = Rect(x: rect.x + style.horizontalPadding, y: rect.y + style.verticalPadding,
                         width: max(0, rect.width - style.horizontalPadding * 2), height: max(0, rect.height - style.verticalPadding * 2))

        struct Painted { var line: Range<Int>; var words: String; var y: Double; var selected: (Double, Double)?; var marked: (Double, Double)? }
        let (painted, caret, blinkOn) = lock.withLock { () -> ([Painted], (Double, Double)?, Bool) in
            editing.reconcile(with: text)
            self.measure = measure
            fontSize = style.fontSize
            font = style.font
            let lines = wrapping(editing.text, width: inner.width, style: style, measure: measure)
            let caretLine = TextWrap.line(of: editing.caret, in: lines)
            // Keep the caret's line in view.
            let top = Double(caretLine) * height
            if top < scrollY { scrollY = top }
            if top + height > scrollY + inner.height { scrollY = top + height - inner.height }
            scrollY = min(max(0, scrollY), max(0, Double(lines.count) * height - inner.height))
            origin = Point(x: inner.x, y: inner.y)
            if editing.revision != seenRevision { seenRevision = editing.revision; blinkOrigin = time }

            func span(_ range: Range<Int>?, _ line: Range<Int>) -> (Double, Double)? {
                guard let range, range.lowerBound <= line.upperBound, range.upperBound >= line.lowerBound else { return nil }
                let from = max(range.lowerBound, line.lowerBound), to = min(range.upperBound, line.upperBound)
                // A selection that runs on past the line's end shows a little of the break.
                let past = range.upperBound > line.upperBound ? 4.0 : 0
                return (x(of: from, on: line, measure), x(of: to, on: line, measure) + past)
            }
            var painted: [Painted] = []
            for (number, line) in lines.enumerated() {
                let y = inner.y + Double(number) * height - scrollY
                guard y + height > inner.y, y < inner.maxY else { continue }
                painted.append(Painted(line: line, words: editing.substring(line), y: y,
                                       selected: span(editing.selection, line), marked: span(editing.marked, line)))
            }
            let caret = (x(of: editing.caret, on: lines[caretLine], measure), inner.y + Double(caretLine) * height - scrollY)
            let since = time - blinkOrigin
            let on = since < 0.5 || Int(((since - 0.5) / 0.53).rounded(.down)) % 2 == 1
            return (painted, editing.selection == nil ? caret : nil, on)
        }

        canvas.fillRoundedRect(rect, cornerRadius: style.cornerRadius, color: colors.background)
        canvas.pushClip(inner)
        if text.isEmpty, !placeholder.isEmpty {
            canvas.drawText(placeholder, in: Rect(x: inner.x, y: inner.y, width: inner.width, height: height),
                            fontSize: style.fontSize, font: style.font, color: colors.placeholder, alignment: .leading, outline: nil)
        }
        for line in painted {
            if let (from, to) = line.selected {
                canvas.fillRect(Rect(x: inner.x + from, y: line.y, width: max(0, to - from), height: height), color: colors.selection)
            }
            if !line.words.isEmpty {
                canvas.drawText(line.words, in: Rect(x: inner.x, y: line.y, width: inner.width + 4, height: height),
                                fontSize: style.fontSize, font: style.font, color: colors.text, alignment: .leading, outline: nil)
            }
            if let (from, to) = line.marked {
                canvas.fillRect(Rect(x: inner.x + from, y: line.y + height - 2, width: max(2, to - from), height: 2), color: colors.caret)
            }
        }
        if focused, blinkOn, let (x, y) = caret {
            canvas.fillRect(Rect(x: inner.x + x - 1, y: y + 1, width: 2, height: height - 2), color: colors.caret)
        }
        canvas.popClip()
        canvas.strokeRoundedRect(rect.inset(by: EdgeInsets(style.borderWidth / 2)), cornerRadius: style.cornerRadius,
                                 color: focused ? colors.focusedBorder : colors.border,
                                 lineWidth: focused ? style.borderWidth + 0.5 : style.borderWidth)
    }
}
