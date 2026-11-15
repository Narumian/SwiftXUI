import Foundation

public struct _MIDILearnTargetModifier<Content: XView>: XView, _PrimitiveXView {
    public typealias Body = Never
    let content: Content
    let target: MIDILearnTarget

    @XUIActor
    func _lower(id: StateIdentity, store: StateStore) async -> [LayoutNode] {
        let wrapper = LayoutNode(layout: PassthroughLayout(), children: await lower(content, id: id, store: store))
        wrapper.midiLearn = target
        return [wrapper]
    }
}

public struct _MIDILearnPassthroughModifier<Content: XView>: XView, _PrimitiveXView {
    public typealias Body = Never
    let content: Content

    @XUIActor
    func _lower(id: StateIdentity, store: StateStore) async -> [LayoutNode] {
        let wrapper = LayoutNode(layout: PassthroughLayout(), children: await lower(content, id: id, store: store))
        wrapper.midiLearnPassthrough = true
        return [wrapper]
    }
}

public extension XView {
    /// Lets this view be bound to a MIDI control in learn mode (`MIDILearnStore`). Outside the mode it
    /// changes nothing. In the mode the view's own gestures stop and an overlay takes its place.
    func midiLearnTarget(_ target: MIDILearnTarget) -> _MIDILearnTargetModifier<Self> {
        _MIDILearnTargetModifier(content: self, target: target)
    }

    /// Keeps this view working while learn mode is on, for the control that ends the mode.
    func midiLearnPassthrough() -> _MIDILearnPassthroughModifier<Self> {
        _MIDILearnPassthroughModifier(content: self)
    }
}

/// What the overlay of a target looks like, from its status.
enum MIDILearnOverlay {
    static func draw(_ target: MIDILearnTarget, status: MIDILearnStatus, in rect: Rect, tint: XColorValue,
                     context: RenderContext) {
        let canvas = context.canvas
        let radius = min(6, min(rect.width, rect.height) / 4)
        let color: XColorValue
        let fillOpacity: Double
        let lineWidth: Double
        switch status {
        case .none:
            color = XColorValue(1, 1, 1, 0.7); fillOpacity = 0.12; lineWidth = 1.5
        case .assigned:
            color = tint; fillOpacity = 0.2; lineWidth = 2
        case .learning:
            let pulse = 0.5 + 0.5 * sin(context.environment.fxTime * 7)
            color = XColorValue(1, 0.78, 0.2); fillOpacity = 0.25 + 0.2 * pulse; lineWidth = 3
        }
        canvas.fillRoundedRect(rect, cornerRadius: radius, color: color.opacity(fillOpacity))
        canvas.strokeRoundedRect(rect, cornerRadius: radius, color: color, lineWidth: lineWidth)

        let text: String?
        switch status {
        case .none: text = nil
        case .assigned(let name): text = name
        case .learning: text = "…"
        }
        guard let text, rect.width > 24, rect.height > 14 else { return }
        let fontSize = 10.0
        let size = canvas.measureText(text, fontSize: fontSize, font: .numeric)
        let badge = Rect(x: rect.x + 2, y: rect.y + 2,
                         width: min(rect.width - 4, size.width + 8), height: min(rect.height - 4, size.height + 4))
        canvas.fillRoundedRect(badge, cornerRadius: 3, color: XColorValue(0, 0, 0, 0.7))
        canvas.drawText(text, in: badge, fontSize: fontSize, font: .numeric, color: .white,
                        alignment: .center, outline: nil)
    }
}
