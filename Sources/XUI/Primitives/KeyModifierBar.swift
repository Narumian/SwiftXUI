import Foundation
import XRender

/// A compact row of latched modifier controls backed by the host's shared input state. Shift, Option, Command and
/// Control are drawn as their key symbols, which few fonts have; a button too narrow for its title shows the symbol alone.
public struct KeyModifierBar: XView {
    /// The colours of the keys, at rest and held.
    public struct Look: Sendable {
        public var fill = XColorValue(0.14, 0.16, 0.17), stroke = XColorValue(0.26, 0.29, 0.30)
        public var heldFill = XColorValue(0.21, 0.35, 0.30), heldStroke = XColorValue(0.42, 0.61, 0.53)
        public var title = XColorValue(0.72, 0.76, 0.77)
        public init() {}
    }

    public struct Item: Identifiable, Sendable {
        public let id: String
        public let modifier: KeyModifiers
        public let symbol: String
        public let title: String
        public let midiTarget: MIDILearnTarget?

        public init(id: String, modifier: KeyModifiers, symbol: String, title: String,
                    midiTarget: MIDILearnTarget? = nil) {
            self.id = id
            self.modifier = modifier
            self.symbol = symbol
            self.title = title
            self.midiTarget = midiTarget
        }
    }

    @EnvironmentObject private var state: KeyModifierState
    private let items: [Item]
    private let look: Look

    public init(items: [Item], look: Look = Look()) { self.items = items; self.look = look }

    public var body: some XView {
        let state = state, items = items, look = look
        GeometryReader { space in
        let each = (space.size.width - 4 * Double(max(0, items.count - 1))) / Double(max(1, items.count))
        // The titles are shown when the longest fits beside its symbol, at about seven and a half points a letter: all or none.
        let titled = each >= 16 + 4 + Double(items.map(\.title.count).max() ?? 0) * 7.5 + 14
        HStack(spacing: 4) {
            ForEach(items) { item in
                let softwareActive = state.snapshot.software.contains(item.modifier)
                let active = state.snapshot.effective.contains(item.modifier)
                let fill = active ? look.heldFill : look.fill
                let stroke = active ? look.heldStroke : look.stroke
                let content = HStack(spacing: 4) {
                    Self.symbol(item, color: .white)
                    if titled {
                        Text(item.title, size: 9, color: active ? .white : look.title)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44)
                .background { RoundedRectangle(cornerRadius: 6, fill: fill) }
                .border(stroke, width: 1, cornerRadius: 6)
                .onTapGesture(id: "modifier.\(item.id)", label: "Toggle \(item.title)") {
                    state.setSoftware(item.modifier, active: !softwareActive)
                }
                .gesture(PressGesture()
                    .onPressed { state.setSoftware(item.modifier, active: true) }
                    .onReleased { state.setSoftware(item.modifier, active: false) }
                    .onCancelled { state.setSoftware(item.modifier, active: false) })
                // Long holds use the momentary PressGesture above; recognizing the hold suppresses the tap toggle.
                .onLongPressGesture(minimumDuration: 0.5) {}
                if let target = item.midiTarget {
                    content.midiLearnTarget(target)
                } else {
                    content
                }
            }
        }
        }
    }

    /// The key's symbol, drawn for the four modifier keys and written for anything else.
    static func symbol(_ item: Item, color: XColorValue) -> AnyView {
        let lines = Self.strokes(item.modifier)
        guard !lines.isEmpty else { return AnyView(Text(item.symbol, size: 14, color: color)) }
        return AnyView(DrawLayer { rect, context in
            // Drawn in a box of 16 by 16, kept square and centred.
            let side = min(rect.width, rect.height), scale = side / 16
            let origin = Point(x: rect.x + (rect.width - side) / 2, y: rect.y + (rect.height - side) / 2)
            for line in lines {
                let points = line.points.map { Point(x: origin.x + $0.x * scale, y: origin.y + $0.y * scale) }
                let path = Path(points: points, closed: line.closed)
                guard let bounds = path.bounds else { continue }
                context.canvas.strokePath(path, in: bounds, color: color, lineWidth: max(1, 1.3 * scale))
            }
        }
        .frame(width: 16, height: 16))
    }

    /// The strokes of a key's symbol in a box of 16 by 16; none for a key that is not one of the four.
    static func strokes(_ modifier: KeyModifiers) -> [Path.Subpath] {
        func ring(_ x: Double, _ y: Double, _ r: Double) -> Path.Subpath {
            Path.Subpath(points: (0..<16).map { step in
                let angle = Double(step) / 16 * 2 * .pi
                return Point(x: x + cos(angle) * r, y: y + sin(angle) * r)
            }, closed: true)
        }
        switch modifier {
        case .shift:
            return [Path.Subpath(points: [Point(x: 8, y: 1.5), Point(x: 14.5, y: 8), Point(x: 11, y: 8), Point(x: 11, y: 14.5),
                                          Point(x: 5, y: 14.5), Point(x: 5, y: 8), Point(x: 1.5, y: 8)], closed: true)]
        case .option:
            return [Path.Subpath(points: [Point(x: 1.5, y: 4), Point(x: 5.5, y: 4), Point(x: 10.5, y: 12.5), Point(x: 14.5, y: 12.5)]),
                    Path.Subpath(points: [Point(x: 9.5, y: 4), Point(x: 14.5, y: 4)])]
        case .command:
            return [ring(4, 4, 2.5), ring(12, 4, 2.5), ring(4, 12, 2.5), ring(12, 12, 2.5),
                    Path.Subpath(points: [Point(x: 4, y: 6.5), Point(x: 4, y: 9.5)]), Path.Subpath(points: [Point(x: 12, y: 6.5), Point(x: 12, y: 9.5)]),
                    Path.Subpath(points: [Point(x: 6.5, y: 4), Point(x: 9.5, y: 4)]), Path.Subpath(points: [Point(x: 6.5, y: 12), Point(x: 9.5, y: 12)])]
        case .control:
            return [Path.Subpath(points: [Point(x: 3, y: 10), Point(x: 8, y: 4.5), Point(x: 13, y: 10)])]
        default:
            return []
        }
    }
}
