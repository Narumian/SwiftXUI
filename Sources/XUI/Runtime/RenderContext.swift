import Foundation
import XShader

/// A named-rect export. `.anchor("screen")` on a view makes its resolved frame
/// available as `result.anchors["screen"]`.
public struct AnchorID: Hashable, Sendable, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }

    public static func == (lhs: AnchorID, rhs: AnchorID) -> Bool {
        lhs.rawValue == rhs.rawValue
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(rawValue)
    }
}

public struct AnchorMap {
    private var storage: [String: Rect] = [:]

    public init() {}

    public subscript(_ id: AnchorID) -> Rect? {
        get { storage[id.rawValue] }
        set { storage[id.rawValue] = newValue }
    }

    public subscript(_ id: String) -> Rect? {
        get { storage[id] }
        set { storage[id] = newValue }
    }
}

/// A hit region collected during the walk: the resolved rect plus whatever
/// payload `.region(_:)` carried (the app casts it back, e.g. to `PlayerAction`).
public struct ResolvedRegion {
    public var rect: Rect
    public var payload: AnyHashable
}

/// A shader modifier paired with the frame it resolved to. The backend decides
/// whether the scope becomes a material, layer, or post pass.
public struct ResolvedShader: Sendable, Equatable {
    public var rect: Rect
    public var shader: AnyShader

    public init(rect: Rect, shader: AnyShader) {
        self.rect = rect
        self.shader = shader
    }
}

/// Optional sink implemented by a concrete canvas that can carry resolved
/// shader metadata into its renderer-neutral scene.
public protocol ShaderSink: AnyObject {
    func submit(shaders: [ResolvedShader])
}

/// Optional canvas capability for shaders whose scope is `.layer`. The layout
/// walk brackets the exact view subtree, allowing a renderer to rasterise it
/// independently instead of approximating it with a screen-space rectangle.
public protocol LayerShaderSink: AnyObject {
    func beginLayerShader(_ shader: AnyShader, in rect: Rect)
    func endLayerShader()
}

/// A resolved tap gesture collected during the walk. The action belongs to the
/// view declaration; callers decide when a pointer/touch hit should perform it.
public struct ResolvedTapGesture {
    public var rect: Rect
    public var id: String?
    public var label: String?
    private let action: () -> Void

    init(rect: Rect, id: String?, label: String?, action: @escaping () -> Void) {
        self.rect = rect
        self.id = id
        self.label = label
        self.action = action
    }

    public func perform() {
        action()
    }
}

/// A native help tag resolved to a view's frame. Platform hosts may present it
/// using the operating system's hover delay and edge-aware tooltip placement.
public struct ResolvedToolTip: Equatable, Sendable {
    public var rect: Rect
    /// Empty for a view that only says what Option does.
    public var message: String
    /// What a press does while Option is held, or nil when Option changes nothing here.
    public var option: String?

    public init(rect: Rect, message: String, option: String? = nil) {
        self.rect = rect
        self.message = message
        self.option = option
    }
}

/// A resolved long-press target after layout.
public struct ResolvedLongPressGesture: @unchecked Sendable {
    public let rect: Rect
    public let minimumDuration: Double
    private let action: (@Sendable () -> Void)?

    init(rect: Rect, gesture: LongPressGesture) {
        self.rect = rect
        self.minimumDuration = gesture.minimumDuration
        self.action = gesture._endedAction
    }

    public func perform() { action?() }
}

/// Everything a leaf needs while painting: the canvas, the environment, and the
/// sinks for regions and anchors. Reference type — one instance per render.
public final class RenderContext {
    public let canvas: any XCanvas
    public var environment: EnvironmentValues
    public private(set) var regions: [ResolvedRegion] = []
    public private(set) var shaders: [ResolvedShader] = []
    public private(set) var controls: [ResolvedControl] = []
    public private(set) var tapGestures: [ResolvedTapGesture] = []
    public private(set) var toolTips: [ResolvedToolTip] = []
    public private(set) var dragGestures: [ResolvedDragGesture] = []
    public private(set) var scrollRegions: [ResolvedScrollRegion] = []
    public private(set) var longPressGestures: [ResolvedLongPressGesture] = []
    public private(set) var pressGestures: [ResolvedPressGesture] = []
    public private(set) var dragSources: [ResolvedDragSource] = []
    public private(set) var dropTargets: [ResolvedDropTarget] = []
    public private(set) var contextMenus: [ResolvedContextMenu] = []
    public private(set) var shortcuts: [ResolvedShortcut] = []
    public private(set) var anchors = AnchorMap()
    var inputSuspendedDepth = 0
    var focusScopeStack: [FocusScopeID] = []
    var focusViewports: [FocusViewport] = []
    private var drawingOriginStack: [Point] = []

    /// Learn mode as it stood when this render began, and how many `.midiLearnPassthrough` views enclose the
    /// node being walked. While the mode is on, only those views and the learn overlays take the pointer.
    let learnStore: MIDILearnStore?
    let learnActive: Bool
    var learnPassthroughDepth = 0

    /// Pointer input: taps, drags, presses, menus, regions and controls.
    private var acceptsInput: Bool { inputSuspendedDepth == 0 && (!learnActive || learnPassthroughDepth > 0) }
    /// Input that learn mode leaves alone (scrolling, keyboard shortcuts); a sheet still blocks it.
    private var acceptsNonPointerInput: Bool { inputSuspendedDepth == 0 }

    init(canvas: any XCanvas, environment: EnvironmentValues) {
        self.canvas = canvas
        self.environment = environment
        let store = _EnvironmentObjectContext.currentOrEmpty.object(MIDILearnStore.self)
        learnStore = store
        learnActive = store?.isActive ?? false
    }

    func addRegion(_ rect: Rect, payload: AnyHashable) {
        guard acceptsInput else { return }
        regions.append(ResolvedRegion(rect: rect, payload: payload))
    }

    func addShader(_ rect: Rect, shader: AnyShader) {
        shaders.append(ResolvedShader(rect: rect, shader: shader))
    }

    func addControl(_ control: XControl, rect: Rect) {
        guard acceptsInput else { return }
        let scoped = focusScopeStack.last.map { XControl(id: control.id, label: control.label, scope: $0) } ?? control
        controls.append(ResolvedControl(control: scoped, rect: rect))
        if !focusViewports.isEmpty { revealed.append((scoped, rect, focusViewports)) }
        _EnvironmentObjectContext.currentOrEmpty
            .object(FocusStore.self)?
            .recordControl(scoped, rect: rect, viewports: focusViewports)
    }

    func addTapGesture(_ rect: Rect, id: String?, label: String?, action: @escaping () -> Void) {
        guard acceptsInput else { return }
        tapGestures.append(ResolvedTapGesture(rect: rect, id: id, label: label, action: action))
    }

    func addToolTip(_ rect: Rect, message: String, option: String? = nil) {
        let option = option.flatMap { $0.isEmpty ? nil : $0 }
        guard acceptsInput, !message.isEmpty || option != nil else { return }
        toolTips.append(ResolvedToolTip(rect: rect, message: message, option: option))
    }

    /// Registers a drag target resolved while a DrawLayer paints.
    public func addDragGesture(_ rect: Rect, gesture: DragGesture) {
        guard acceptsInput else { return }
        dragGestures.append(ResolvedDragGesture(rect: rect, gesture: gesture))
    }

    func addScrollRegion(_ rect: Rect, axis: Axis, action: @escaping @Sendable (Double) -> Void) {
        guard acceptsNonPointerInput else { return }
        scrollRegions.append(ResolvedScrollRegion(rect: rect, axis: axis, action: action))
    }

    func addLongPressGesture(_ rect: Rect, gesture: LongPressGesture) {
        guard acceptsInput else { return }
        longPressGestures.append(ResolvedLongPressGesture(rect: rect, gesture: gesture))
    }

    func addPressGesture(_ rect: Rect, gesture: PressGesture) {
        guard acceptsInput else { return }
        pressGestures.append(ResolvedPressGesture(rect: rect, gesture: gesture))
    }

    func addDragSource(_ rect: Rect, _ spec: DragSourceSpec) {
        guard acceptsInput else { return }
        dragSources.append(ResolvedDragSource(rect: rect, spec: spec))
    }

    func addDropTarget(_ rect: Rect, _ spec: DropTargetSpec) {
        guard acceptsInput else { return }
        dropTargets.append(ResolvedDropTarget(rect: rect, spec: spec))
    }

    func addContextMenu(_ rect: Rect, _ spec: ContextMenuSpec) {
        guard acceptsInput else { return }
        contextMenus.append(ResolvedContextMenu(rect: rect, spec: spec))
    }

    func addShortcut(_ spec: ShortcutSpec) {
        guard acceptsNonPointerInput else { return }
        shortcuts.append(ResolvedShortcut(shortcut: spec.shortcut, duringTextEditing: spec.duringTextEditing, focusID: spec.focusID, action: spec.action, release: spec.release))
    }

    /// Paints the learn overlay of `target` over `rect` and lets a tap start learning it and a long press clear it.
    /// Registered after the node's children, so a target inside another one wins.
    func addMIDILearnTarget(_ rect: Rect, _ target: MIDILearnTarget) {
        guard learnActive, inputSuspendedDepth == 0, let learnStore, learnStore.accepts(target) else { return }
        MIDILearnOverlay.draw(target, status: target.status(), in: rect, tint: learnStore.tint, context: self)
        tapGestures.append(ResolvedTapGesture(rect: rect, id: "midi-learn.\(target.id)", label: target.label,
                                              action: { learnStore.tap(target) }))
        longPressGestures.append(ResolvedLongPressGesture(
            rect: rect, gesture: LongPressGesture(minimumDuration: 0.6).onEnded { learnStore.clear(target) }))
    }

    func setAnchor(_ id: AnchorID, _ rect: Rect) {
        anchors[id] = rect
        anchorsSet.append((id, rect))
    }

    // MARK: painting kept and painted again

    /// In the order they were made: the anchors set and the controls a scroll view can bring into view.
    private var anchorsSet: [(AnchorID, Rect)] = []
    private var revealed: [(XControl, Rect, [FocusViewport])] = []
    /// The lowest place a lift moved targets to, by kind.
    var liftedTo: InputMark?
    /// The records being made around the node walked, outermost first.
    var recorders: [PaintRecorder] = []

    static func lowest(_ a: InputMark?, _ b: InputMark?) -> InputMark? {
        guard let a else { return b }
        guard let b else { return a }
        return InputMark(regions: min(a.regions, b.regions), controls: min(a.controls, b.controls), taps: min(a.taps, b.taps),
                         toolTips: min(a.toolTips, b.toolTips), drags: min(a.drags, b.drags),
                         longPresses: min(a.longPresses, b.longPresses), presses: min(a.presses, b.presses),
                         dragSources: min(a.dragSources, b.dragSources), dropTargets: min(a.dropTargets, b.dropTargets),
                         contextMenus: min(a.contextMenus, b.contextMenus))
    }

    /// How far every list a walk adds to has come.
    struct PaintMark {
        var input: InputMark
        var shaders = 0, scrolls = 0, shortcuts = 0, anchors = 0, revealed = 0
    }

    func paintMark() -> PaintMark {
        PaintMark(input: inputMark(), shaders: shaders.count, scrolls: scrollRegions.count, shortcuts: shortcuts.count,
                  anchors: anchorsSet.count, revealed: revealed.count)
    }

    /// What a subtree added to every list: added again in one piece when the subtree is painted from a record.
    struct PaintInput {
        let regions: ArraySlice<ResolvedRegion>, shaders: ArraySlice<ResolvedShader>, controls: ArraySlice<ResolvedControl>
        let taps: ArraySlice<ResolvedTapGesture>, toolTips: ArraySlice<ResolvedToolTip>, drags: ArraySlice<ResolvedDragGesture>
        let scrolls: ArraySlice<ResolvedScrollRegion>, longPresses: ArraySlice<ResolvedLongPressGesture>
        let presses: ArraySlice<ResolvedPressGesture>, dragSources: ArraySlice<ResolvedDragSource>
        let dropTargets: ArraySlice<ResolvedDropTarget>, contextMenus: ArraySlice<ResolvedContextMenu>
        let shortcuts: ArraySlice<ResolvedShortcut>, anchors: ArraySlice<(AnchorID, Rect)>
        let revealed: ArraySlice<(XControl, Rect, [FocusViewport])>
    }

    func input(since mark: PaintMark) -> PaintInput {
        let m = mark.input
        return PaintInput(regions: regions[m.regions...], shaders: shaders[mark.shaders...], controls: controls[m.controls...],
                          taps: tapGestures[m.taps...], toolTips: toolTips[m.toolTips...], drags: dragGestures[m.drags...],
                          scrolls: scrollRegions[mark.scrolls...], longPresses: longPressGestures[m.longPresses...],
                          presses: pressGestures[m.presses...], dragSources: dragSources[m.dragSources...],
                          dropTargets: dropTargets[m.dropTargets...], contextMenus: contextMenus[m.contextMenus...],
                          shortcuts: shortcuts[mark.shortcuts...], anchors: anchorsSet[mark.anchors...],
                          revealed: revealed[mark.revealed...])
    }

    /// Whether anything was added since `mark`.
    func added(since mark: PaintMark) -> Bool {
        let now = paintMark()
        return now.input != mark.input || now.shaders != mark.shaders || now.scrolls != mark.scrolls
            || now.shortcuts != mark.shortcuts || now.anchors != mark.anchors
    }

    /// Whether a lift since the walk began moved targets in front of `mark`: a subtree after it then changed what was before it.
    func liftedBefore(_ mark: PaintMark) -> Bool {
        guard let to = liftedTo else { return false }
        let m = mark.input
        return to.regions < m.regions || to.controls < m.controls || to.taps < m.taps || to.toolTips < m.toolTips
            || to.drags < m.drags || to.longPresses < m.longPresses || to.presses < m.presses
            || to.dragSources < m.dragSources || to.dropTargets < m.dropTargets || to.contextMenus < m.contextMenus
    }

    func add(_ input: PaintInput) {
        regions += input.regions; shaders += input.shaders; controls += input.controls; tapGestures += input.taps
        toolTips += input.toolTips; dragGestures += input.drags; scrollRegions += input.scrolls
        longPressGestures += input.longPresses; pressGestures += input.presses; dragSources += input.dragSources
        dropTargets += input.dropTargets; contextMenus += input.contextMenus; shortcuts += input.shortcuts
        for (id, rect) in input.anchors { setAnchor(id, rect) }
        let focus = _EnvironmentObjectContext.currentOrEmpty.object(FocusStore.self)
        for (control, rect, viewports) in input.revealed {
            revealed.append((control, rect, viewports))
            focus?.recordControl(control, rect: rect, viewports: viewports)
        }
    }

    /// Lets go of everything added since `mark`, to walk a subtree whose record no longer holds.
    func remove(since mark: PaintMark) {
        let m = mark.input
        regions.removeSubrange(m.regions...); shaders.removeSubrange(mark.shaders...); controls.removeSubrange(m.controls...)
        tapGestures.removeSubrange(m.taps...); toolTips.removeSubrange(m.toolTips...); dragGestures.removeSubrange(m.drags...)
        scrollRegions.removeSubrange(mark.scrolls...); longPressGestures.removeSubrange(m.longPresses...)
        pressGestures.removeSubrange(m.presses...); dragSources.removeSubrange(m.dragSources...)
        dropTargets.removeSubrange(m.dropTargets...); contextMenus.removeSubrange(m.contextMenus...)
        shortcuts.removeSubrange(mark.shortcuts...)
        // An anchor set again stands where it was set last, as when walked; the controls' scroll targets are kept by id.
        anchorsSet.removeSubrange(mark.anchors...); revealed.removeSubrange(mark.revealed...)
    }

    /// What painting a subtree depends on in the walk around it besides the canvas: whether input is taken, which focus
    /// scope a control reports, which scroll views reveal it.
    struct PaintSurroundings: Equatable {
        let suspended: Bool, passthrough: Bool, scope: FocusScopeID?, viewports: [Rect]
    }

    var paintSurroundings: PaintSurroundings? {
        // In learn mode an overlay paints what each target learned: it is walked every frame.
        guard !learnActive else { return nil }
        return PaintSurroundings(suspended: inputSuspendedDepth > 0, passthrough: learnPassthroughDepth > 0,
                                 scope: focusScopeStack.last, viewports: focusViewports.flatMap { [$0.rect, $0.content] })
    }

    /// How many pointer targets of each kind are registered so far.
    struct InputMark: Equatable {
        var regions = 0, controls = 0, taps = 0, toolTips = 0, drags = 0, longPresses = 0
        var presses = 0, dragSources = 0, dropTargets = 0, contextMenus = 0
    }

    /// Hit tests take the first target that contains the pointer, which is the one painted first. Targets of a subtree painted
    /// over its siblings are moved in front of the targets registered since `floor`, so they win where they cover them.
    var inputFloors: [InputMark] = []

    func inputMark() -> InputMark {
        InputMark(regions: regions.count, controls: controls.count, taps: tapGestures.count, toolTips: toolTips.count,
                  drags: dragGestures.count, longPresses: longPressGestures.count, presses: pressGestures.count,
                  dragSources: dragSources.count, dropTargets: dropTargets.count, contextMenus: contextMenus.count)
    }

    func liftInput(since mark: InputMark, to floor: InputMark) {
        func lift<T>(_ list: inout [T], _ since: Int, _ floor: Int) {
            guard since < list.count, floor < since else { return }
            let moved = Array(list[since...])
            list.removeSubrange(since...)
            list.insert(contentsOf: moved, at: floor)
        }
        liftedTo = Self.lowest(liftedTo, floor)
        lift(&regions, mark.regions, floor.regions)
        lift(&controls, mark.controls, floor.controls)
        lift(&tapGestures, mark.taps, floor.taps)
        lift(&toolTips, mark.toolTips, floor.toolTips)
        lift(&dragGestures, mark.drags, floor.drags)
        lift(&longPressGestures, mark.longPresses, floor.longPresses)
        lift(&pressGestures, mark.presses, floor.presses)
        lift(&dragSources, mark.dragSources, floor.dragSources)
        lift(&dropTargets, mark.dropTargets, floor.dropTargets)
        lift(&contextMenus, mark.contextMenus, floor.contextMenus)
    }

    /// Register a hit region from inside a `DrawLayer` — for sub-areas a leaf
    /// paints itself (per-enemy hitboxes, a row of buttons drawn in one pass).
    public func hitRegion(_ rect: Rect, _ payload: some Hashable) {
        guard acceptsInput else { return }
        let origin = drawingOriginStack.last ?? .zero
        regions.append(ResolvedRegion(
            rect: rect.offsetBy(dx: origin.x, dy: origin.y),
            payload: AnyHashable(payload)
        ))
    }

    /// Runs imperative drawing code in a local coordinate system. SceneKit
    /// uses this for `SceneDraw`; the layout walk still keeps all resolved
    /// metadata in absolute canvas coordinates.
    public func withDrawingOrigin<T>(_ origin: Point, _ body: () throws -> T) rethrows -> T {
        drawingOriginStack.append(origin)
        defer { drawingOriginStack.removeLast() }
        return try body()
    }
}

/// What a render pass produces. `scene` lives on the concrete canvas; this is
/// the layout-derived metadata the app folds into its own `Output`.
public struct RenderResult {
    public var regions: [ResolvedRegion]
    public var shaders: [ResolvedShader]
    public var controls: [ResolvedControl]
    public var tapGestures: [ResolvedTapGesture]
    public var toolTips: [ResolvedToolTip]
    public var dragGestures: [ResolvedDragGesture]
    public var scrollRegions: [ResolvedScrollRegion]
    public var longPressGestures: [ResolvedLongPressGesture]
    public var pressGestures: [ResolvedPressGesture]
    public var dragSources: [ResolvedDragSource]
    public var dropTargets: [ResolvedDropTarget]
    public var contextMenus: [ResolvedContextMenu]
    public var shortcuts: [ResolvedShortcut]
    public var anchors: AnchorMap

    public init(
        regions: [ResolvedRegion],
        shaders: [ResolvedShader] = [],
        controls: [ResolvedControl] = [],
        tapGestures: [ResolvedTapGesture] = [],
        toolTips: [ResolvedToolTip] = [],
        dragGestures: [ResolvedDragGesture] = [],
        scrollRegions: [ResolvedScrollRegion] = [],
        longPressGestures: [ResolvedLongPressGesture] = [],
        pressGestures: [ResolvedPressGesture] = [],
        dragSources: [ResolvedDragSource] = [],
        dropTargets: [ResolvedDropTarget] = [],
        contextMenus: [ResolvedContextMenu] = [],
        shortcuts: [ResolvedShortcut] = [],
        anchors: AnchorMap
    ) {
        self.regions = regions
        self.shaders = shaders
        self.controls = controls
        self.tapGestures = tapGestures
        self.toolTips = toolTips
        self.dragGestures = dragGestures
        self.scrollRegions = scrollRegions
        self.longPressGestures = longPressGestures
        self.pressGestures = pressGestures
        self.dragSources = dragSources
        self.dropTargets = dropTargets
        self.contextMenus = contextMenus
        self.shortcuts = shortcuts
        self.anchors = anchors
    }

    /// First region whose payload is of type `T`, hit-tested against `point`.
    public func hit<T>(_ point: Point, as type: T.Type = T.self) -> T? {
        for region in regions where region.rect.contains(point) {
            if let match = region.payload.base as? T { return match }
        }
        return nil
    }

    /// Perform the first closure tap gesture whose resolved rect contains
    /// `point`. Returns whether a gesture handled the point.
    @discardableResult
    public func tap(_ point: Point) -> Bool {
        for gesture in tapGestures where gesture.rect.contains(point) {
            gesture.perform()
            return true
        }
        return false
    }
}
