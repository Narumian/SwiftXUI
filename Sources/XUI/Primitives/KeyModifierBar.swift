import Foundation
import XRender

/// A compact row of latched modifier controls backed by the host's shared input state.
public struct KeyModifierBar: XView {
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

    public init(items: [Item]) { self.items = items }

    public var body: some XView {
        let state = state
        HStack(spacing: 4) {
            ForEach(items) { item in
                let softwareActive = state.snapshot.software.contains(item.modifier)
                let active = state.snapshot.effective.contains(item.modifier)
                let fill = active ? XColorValue(0.21, 0.35, 0.30) : XColorValue(0.14, 0.16, 0.17)
                let stroke = active ? XColorValue(0.42, 0.61, 0.53) : XColorValue(0.26, 0.29, 0.30)
                let content = HStack(spacing: 4) {
                    Text(item.symbol, size: 14, color: .white)
                    Text(item.title, size: 9, color: active ? .white : XColorValue(0.72, 0.76, 0.77))
                        .lineLimit(1)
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
