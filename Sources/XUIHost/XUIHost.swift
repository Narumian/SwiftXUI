import Dispatch
import XRender
import XUI

/// The high-level bridge from an XView tree to one renderer-neutral frame.
///
/// `XUIHost` owns the persistent `StateStore` and the concrete `SceneCanvas`.
/// Callers only provide the root view for each frame; the lower-level
/// `LayoutHost` and canvas plumbing stay behind this boundary.
public final class XUIHost: @unchecked Sendable {
    public var size: RenderSize
    public var background: RenderColor
    public var environment: EnvironmentValues {
        didSet { environmentRevision &+= 1 }
    }
    public var fonts: FontBook? {
        didSet { if fonts != oldValue { measurementRevision &+= 1 } }
    }
    public var images: [ImageSource: TextureID]
    public var imageResolver: (@Sendable (ImageSource) -> TextureID?)?
    public let focusStore: FocusStore
    /// Modifier state shared by platform input, touch controls and every view in the tree.
    public var keyModifierState: KeyModifierState
    /// Which text field has the keyboard. Shared with every `TextField` in the tree.
    public let textFocus: TextFocusStore
    /// Which drag is under way, and the context menu. Shared with every draggable view in the tree.
    public let dragDrop: DragDropStore
    /// The `.keyboardShortcut`s of the frame on screen.
    public let shortcuts = KeyShortcutTable()
    /// Which `.keyFocusArea` the keyboard is aimed at; a press inside an area aims it there.
    public var keyFocus: KeyFocusStore { shortcuts.keyFocus }
    /// Which undo manager undo and redo reach: the window's own (`undoFocus.root`), or that of the view a press gave the
    /// focus to (`.undoManager(_:)`).
    public let undoFocus = XUndoFocus()
    /// The window's own undo manager: what views get as `@EnvironmentObject var undoManager: XUndoManager` unless an
    /// ancestor has one of its own. An application may put its document's manager here.
    public var undoManager: XUndoManager {
        get { undoFocus.root }
        set { undoFocus.root = newValue }
    }
    /// The help tags and Option hints, drawn by the pointer on top of the frame.
    public let toolTips = ToolTipStore()
    /// Where copy / cut / paste go. The platform shell replaces this with the system pasteboard.
    public var clipboard: any XClipboard = InMemoryClipboard()

    private let store = StateStore(tracksLayoutChanges: true)
    private var measurementRevision: UInt64 = 0
    private var environmentRevision: UInt64 = 0
    private var inputRevision: UInt64 = 0
    /// The pointers that are down now: pressed, and neither ended nor cancelled yet. An application reads it to tell one
    /// gesture from the next (what a hand changes between a press and its release is one change).
    @XUIActor public private(set) var pointersDown: Set<Int> = []
    private struct LayoutKey: Equatable {
        let rootType: ObjectIdentifier
        let size: RenderSize
        let measurement: UInt64
        let environment: UInt64
        let state: UInt64
        let input: UInt64
        let keyModifiers: UInt64
        let application: UInt64
        let textFocus: Int
        let keyboardPolicy: KeyboardPolicy
        let focus: ControlID?
        let keyFocus: String?
    }
    private var placedLayout: (key: LayoutKey, root: LayoutHost.PlacedRoot)?
    /// What a kept subtree may read besides its own revision and state, and how many times that changed.
    private var surroundings: Surroundings?
    private var surroundingsRevision: UInt64 = 0
    private struct Surroundings: Equatable {
        let environment: UInt64
        let keyModifiers: UInt64
        let textFocus: Int
        let keyboardPolicy: KeyboardPolicy
        let focus: ControlID?
        let keyFocus: String?
    }
    private final class DrawingEpoch {}
    private var drawingEpoch = DrawingEpoch()
    /// What every recorded drawing depends on. A node placed anew has no recording of its own; one kept from before
    /// (a `RetainedLayout`, the whole window) draws as it did while these stay.
    private var drawnWith: DrawnWith?
    private struct DrawnWith: Equatable {
        let measurement: UInt64
        let environment: UInt64
        let size: RenderSize
    }
    /// Slop is in logical canvas units. A phone shows the canvas at about 0.36pt per unit, so the
    /// 10-unit default is under 4pt of finger travel and a plain tap reads as a drag.
    private var gestureRuntime = GestureRuntime(tapSlop: 24)
    private var lastFrame: XUIFrame?
    private var gamepadSource: GamepadInputSource?

    public init(
        size: RenderSize,
        background: RenderColor = RenderColor(0, 0, 0, 0),
        environment: EnvironmentValues = EnvironmentValues(),
        fonts: FontBook? = nil,
        images: [ImageSource: TextureID] = [:],
        imageResolver: (@Sendable (ImageSource) -> TextureID?)? = nil,
        keyModifierState: KeyModifierState = KeyModifierState(),
        focusStore: FocusStore = FocusStore(),
        textFocus: TextFocusStore = TextFocusStore(),
        dragDrop: DragDropStore = DragDropStore()
    ) {
        self.size = size
        self.background = background
        self.environment = environment
        self.fonts = fonts
        self.images = images
        self.imageResolver = imageResolver
        self.keyModifierState = keyModifierState
        self.focusStore = focusStore
        self.textFocus = textFocus
        self.dragDrop = dragDrop
        textFocus.hostManagesFrames = true
        dragDrop.capturePointer = { [weak self] id in self?.gestureRuntime.cancel(pointerID: id) }
    }

    /// Renders one XView declaration pass into a renderer-neutral frame.
    ///
    /// The returned `Scene` is intentionally still available as an escape
    /// hatch while the platform renderer boundary is being built. Normal app
    /// code should consume the frame through the eventual XUI application
    /// host instead of touching the scene directly.
    @discardableResult
    @XUIActor
    public func render<V: XView>(_ view: V, time: Double? = nil) async -> XUIFrame {
        await render(time: time, layoutRevision: nil) { view }
    }

    @XUIActor
    func render<V: XView>(time: Double?, layoutRevision: UInt64?, view: @XUIActor () async -> V) async -> XUIFrame {
        var frameEnvironment = environment
        if let time { frameEnvironment.fxTime = time }
        frameEnvironment.environmentObject(focusStore)
        frameEnvironment.environmentObject(keyModifierState)
        frameEnvironment.environmentObject(textFocus)
        frameEnvironment.environmentObject(dragDrop)
        frameEnvironment.environmentObject(keyFocus)
        frameEnvironment.environmentObject(undoFocus)
        frameEnvironment.environmentObject(undoFocus.root)
        dragDrop.beginFrame(clock: frameEnvironment.fxTime)

        let surface = SceneCanvas(
            size: size,
            background: background,
            fonts: fonts,
            images: images,
            imageResolver: imageResolver
        )
        textFocus.beginFrame()
        // Drag geometry and menu transitions depend on the presentation clock.
        // Discard those roots so a settled drag cannot leave a cached preview.
        let revision = dragDrop.isDragging || dragDrop.isMenuOpen ? nil : layoutRevision
        let key = revision.map {
            LayoutKey(rootType: ObjectIdentifier(V.self), size: size, measurement: measurementRevision,
                      environment: environmentRevision, state: store.layoutRevision, input: inputRevision,
                      keyModifiers: keyModifierState.snapshot.revision,
                      application: $0, textFocus: textFocus.revision, keyboardPolicy: textFocus.keyboardPolicy,
                      focus: focusStore.selectedID, keyFocus: keyFocus.focusedID)
        }
        // What the views read of outside them is asked once this frame, here first: read differently, the screen is
        // declared again, and each part kept inside it says for itself whether it is.
        store.beginFrame()
        let previous = if let key, let placedLayout, placedLayout.key == key, !store.needsLayoutNextFrame, placedLayout.root.holds(in: store) {
            placedLayout.root
        } else {
            nil as LayoutHost.PlacedRoot?
        }
        if key != nil {
            let now = DrawnWith(measurement: measurementRevision, environment: environmentRevision, size: size)
            if now != drawnWith { drawingEpoch = DrawingEpoch(); drawnWith = now }
            surface.drawingEpoch = drawingEpoch
        }
        let now = Surroundings(environment: environmentRevision, keyModifiers: keyModifierState.snapshot.revision,
                               textFocus: textFocus.revision, keyboardPolicy: textFocus.keyboardPolicy,
                               focus: focusStore.selectedID, keyFocus: keyFocus.focusedID)
        if now != surroundings { surroundings = now; surroundingsRevision &+= 1 }
        let (layout, root) = await LayoutHost(
            canvas: Size(width: Double(size.width), height: Double(size.height)),
            environment: frameEnvironment,
            measurementRevision: measurementRevision,
            // What is lifted shows an empty slot where it was, and a menu's items are made as it opens.
            keepRevision: dragDrop.isDragging || dragDrop.isMenuOpen ? nil : surroundingsRevision
        ).render(into: surface, store: store, reusing: previous, view: view)
        // Save the key from before declaration so writes during an awaited
        // layout pass cause another pass instead of being marked consumed.
        // A tree placed before is let go away from the frame: taking thousands of nodes apart is no part of drawing.
        let retired = Retired(previous == nil ? placedLayout?.root : nil)
        placedLayout = key.map { ($0, root) }
        Retired.queue.async { retired.value = nil }
        textFocus.endFrame()
        dragDrop.endFrame(layout)
        shortcuts.replace(with: layout.shortcuts)
        // A view with an undo manager of its own that is gone from the screen no longer has the focus.
        undoFocus.shown(layout.regions.compactMap { $0.payload.base as? XUndoArea })

        focusStore.selectedID = FocusNavigator.selectInitial(
            in: layout.controls,
            current: focusStore.selectedID
        )
        // On top of everything, after the layout: the tag for where the pointer is.
        toolTips.paint(on: surface, size: Size(width: Double(size.width), height: Double(size.height)), toolTips: layout.toolTips,
                       time: frameEnvironment.fxTime, option: keyModifierState.snapshot.effective.contains(.option),
                       drag: dragDrop.dragLabel, menuOpen: dragDrop.isMenuOpen)
        var stats = XUIFrameStats(measureCalls: surface.measureCalls, layoutPasses: previous == nil ? 1 : 0,
                                  staticDrawHits: surface.staticDrawHits, staticDrawMisses: surface.staticDrawMisses)
        stats.paintedFromRecords = surface.paintedFromRecords
        let frame = XUIFrame(scene: surface.scene, layout: layout, stats: stats)
        lastFrame = frame
        return frame
    }

    @XUIActor
    func invalidateLayoutAfterInput() { inputRevision &+= 1 }

    /// Routes a renderer-neutral pointer sample through the current frame's
    /// XUI gesture regions.
    @discardableResult
    @XUIActor
    public func pointer(_ event: PointerEvent, in frame: XUIFrame) -> Bool {
        let point = Point(x: Double(event.position.x), y: Double(event.position.y))
        if event.phase == .began { toolTips.press(at: point) } else { toolTips.move(to: point) }
        switch event.phase {
        case .began: pointersDown.insert(event.id)
        case .ended, .cancelled: pointersDown.remove(event.id)
        default: break
        }
        let taken = routePointer(event, in: frame)
        // A pointer that only moves changes nothing a view can read by itself: whatever a gesture changes in the state a
        // view declares from is noted by the state store (which keeps the layout key current), and what a view draws
        // from a live value is read when it paints. Invalidating the placed layout on every sample re-declared and
        // re-placed the whole window each frame while the mouse merely moved or a slider was turned.
        if event.phase != .moved { invalidateLayoutAfterInput() }
        return taken
    }

    @XUIActor
    private func routePointer(_ event: PointerEvent, in frame: XUIFrame) -> Bool {
        let position = Point(x: Double(event.position.x), y: Double(event.position.y))
        // A press outside every field and outside the keyboard dismisses the keyboard.
        if event.phase == .began { textFocus.blurIfOutside(position) }
        // The on-screen keyboard takes its own fingers (several can type at once) before gestures do.
        let input = PointerInput(
            id: event.id, phase: Self.pointerPhase(event.phase), position: position, timestamp: event.timestamp
        )
        if textFocus.handleKeyboardPointer(input) { return true }
        // A press aims the keyboard at the key focus area under it, or at none.
        if event.phase == .began { keyFocus.focus(frame.layout.hit(position, as: KeyFocusArea.self)?.id) }
        // A press aims undo and redo too: at the manager of the innermost view under it that has one, or at the window's.
        if event.phase == .began, frame.layout.hit(position, as: XUndoFocusKept.self) == nil {
            let areas = frame.layout.regions.filter { $0.rect.contains(position) && $0.payload.base is XUndoArea }
            let innermost = areas.min { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }
            undoFocus.focus((innermost?.payload.base as? XUndoArea)?.undoManager)
        }
        // A lifted drag owns its pointer; a press that might lift is only watched until it does.
        if dragDrop.handle(input, in: frame.layout) { return true }
        return gestureRuntime.handle(
            input,
            in: frame.layout
        )
    }

    /// The pointer moved with no button down, or left the view (nil): the help tag under it is drawn with the next frame.
    public func hover(at position: RenderPoint?) {
        toolTips.move(to: position.map { Point(x: Double($0.x), y: Double($0.y)) })
    }

    /// A wheel or trackpad scroll at `position`. `delta` is how far the content should move, in points (the sign
    /// of a drag's translation, with the system's natural-scrolling setting already applied).
    /// Returns whether a scrolling view took it, so the caller draws again.
    @discardableResult
    @XUIActor
    public func scroll(at position: RenderPoint, by delta: RenderPoint, in frame: XUIFrame) -> Bool {
        defer { invalidateLayoutAfterInput() }
        return frame.layout.scroll(at: Point(x: Double(position.x), y: Double(position.y)),
                                   by: Point(x: Double(delta.x), y: Double(delta.y)))
    }

    /// Cancels the pointer sequence in progress (the app lost focus): a held `PressGesture` is told.
    @XUIActor
    public func cancelPointers() {
        gestureRuntime.cancelAll()
        invalidateLayoutAfterInput()
    }

    /// A secondary click (or the platform's long-press gesture for a menu) at `position`.
    @discardableResult
    @XUIActor
    public func contextClick(at position: RenderPoint) -> Bool {
        defer { invalidateLayoutAfterInput() }
        return dragDrop.contextClick(at: Point(x: Double(position.x), y: Double(position.y)))
    }

    /// Routes a gamepad direction or button into the current focus tree.
    /// Render the host again after this call so the focus ring and any
    /// focus-driven ScrollView adjustment become visible.
    @discardableResult
    @XUIActor
    public func gamepad(_ input: GamepadInput, in frame: XUIFrame) -> Bool {
        defer { invalidateLayoutAfterInput() }
        switch input {
        case .direction(let direction):
            let next = FocusNavigator.next(
                from: focusStore.selectedID,
                direction: direction,
                controls: frame.layout.controls
            )
            guard let next, next != focusStore.selectedID else { return false }
            focusStore.selectAndReveal(next)
            return true

        case .confirm:
            guard
                let selectedID = focusStore.selectedID,
                let selected = frame.layout.controls.first(where: { $0.control.id == selectedID })
            else { return false }
            return frame.layout.tap(Point(x: selected.rect.midX, y: selected.rect.midY))

        case .back:
            return false
        }
    }

    /// Starts a native GameController input source and routes its events to
    /// the most recently rendered frame. The next display-loop render shows
    /// the updated focus ring and scroll position.
    @XUIActor
    public func startGamepadInput() -> GamepadInputSource {
        gamepadSource?.stop()
        let source = GamepadInputSource()
        source.onInput = { [weak self] input in
            Task { @XUIActor [weak self] in
                guard let self, let frame = self.lastFrame else { return }
                _ = self.gamepad(input, in: frame)
            }
        }
        source.start()
        gamepadSource = source
        return source
    }

    @XUIActor
    public func stopGamepadInput() {
        gamepadSource?.stop()
        gamepadSource?.onInput = nil
        gamepadSource = nil
    }

    private static func pointerPhase(_ phase: PointerPhase) -> PointerInputPhase {
        switch phase {
        case .began: .began
        case .moved: .moved
        case .ended: .ended
        case .cancelled: .cancelled
        }
    }
}

/// The result of one XUIHost declaration pass.
public struct XUIFrame {
    public let scene: Scene
    public let layout: RenderResult
    public let stats: XUIFrameStats

    public init(scene: Scene, layout: RenderResult, stats: XUIFrameStats = XUIFrameStats()) {
        self.scene = scene
        self.layout = layout
        self.stats = stats
    }
}

/// Counters from building one frame, for finding what a view costs.
public struct XUIFrameStats: Sendable, Equatable {
    /// Text-width requests made by layout and drawing.
    public var measureCalls = 0
    public var layoutPasses: Int
    public var staticDrawHits: Int
    public var staticDrawMisses: Int
    /// Kept subtrees painted from what they painted before, without walking them.
    public var paintedFromRecords = 0
    public init(measureCalls: Int = 0, layoutPasses: Int = 0, staticDrawHits: Int = 0, staticDrawMisses: Int = 0) {
        self.measureCalls = measureCalls
        self.layoutPasses = layoutPasses
        self.staticDrawHits = staticDrawHits
        self.staticDrawMisses = staticDrawMisses
    }
}

/// What is no longer drawn, held only until a queue of its own lets it go.
private final class Retired: @unchecked Sendable {
    static let queue = DispatchQueue(label: "xui.retired", qos: .utility)
    var value: Any?
    init(_ value: Any?) { self.value = value }
}
