import Foundation

/// The two-pass walk over a lowered `LayoutNode` tree: measure top-down with a
/// proposal, then place top-down writing absolute frames, then paint.
enum LayoutEngine {
    static func measure(_ node: LayoutNode, _ proposal: ProposedSize, _ context: LayoutContext) -> Size {
        node.measure(proposal, context)
    }

    /// Place `node` at `rect` and recurse. `placeChildren` fills the direct
    /// children's frames; we then walk each subtree.
    @XUIActor
    static func place(_ node: LayoutNode, in rect: Rect, _ context: LayoutContext) async {
        node.frame = rect
        if let make = node.lazyChildren {
            node.children = await make(rect, context)
            if node.lazyChildrenArePlaced { return }
        }
        let profiling = XViewProfiler.isEnabled
        let layoutType = profiling ? String(reflecting: type(of: node.layout)) : ""
        let placeStart = XViewProfiler.beginPlacement(type: layoutType)
        node.layout.placeChildren(in: rect, node.children, context)
        XViewProfiler.endPlacement(type: layoutType, startedAt: placeStart)
        for child in node.children {
            await place(child, in: child.frame, context)
        }
    }

    /// Paint the tree and collect anchors / regions. Parent paints before its
    /// children, so children land on top.
    static func render(_ node: LayoutNode, into context: RenderContext) {
        if node.keepsPainting, let sink = context.canvas as? any PaintRecordingSink {
            paintKept(node, sink, into: context)
            return
        }
        walk(node, into: context)
    }

    private static func walk(_ node: LayoutNode, into context: RenderContext) {
        if node.plain {
            if let draw = node.draw { paint(node, draw, into: context) }
            for child in node.children { render(child, into: context) }
            return
        }
        let liftMark = node.liftsInput && !context.inputFloors.isEmpty ? context.inputMark() : nil
        if node.blocksInput { context.inputSuspendedDepth += 1 }
        if node.midiLearnPassthrough { context.learnPassthroughDepth += 1 }
        if let scope = node.focusScopeOverride { context.focusScopeStack.append(scope) }
        defer {
            if node.blocksInput { context.inputSuspendedDepth -= 1 }
            if node.midiLearnPassthrough { context.learnPassthroughDepth -= 1 }
            if node.focusScopeOverride != nil { context.focusScopeStack.removeLast() }
        }
        if let id = node.anchor {
            context.setAnchor(id, node.frame)
        }
        if let payload = node.region {
            context.addRegion(node.frame, payload: payload)
        }
        let layerShader = node.shader.flatMap { $0.scope == .layer ? $0 : nil }
        if let shader = node.shader {
            context.addShader(node.frame, shader: shader)
        }
        if let layerShader {
            // What is painted into a layer lands in the layer's own commands: a record around it cannot replay a part of it.
            for recorder in context.recorders { recorder.broken = true }
            (context.canvas as? LayerShaderSink)?.beginLayerShader(layerShader, in: node.frame)
        }
        if let control = node.control {
            context.addControl(control, rect: node.frame)
        }
        if node.toolTip != nil || node.optionHint != nil {
            context.addToolTip(node.frame, message: node.toolTip ?? "", option: node.optionHint)
        }
        if let action = node.tapGesture, !node.tapGestureAfterChildren {
            context.addTapGesture(node.frame, id: node.tapGestureID, label: node.tapGestureLabel, action: action)
        }
        let transform = node.transformInFrame?(node.frame) ?? node.transform
        let transformed = transform.map { !$0.isIdentity } ?? false
        if transformed { context.canvas.pushTransform(transform!) }
        if node.clipsToBounds { context.canvas.pushClip(node.frame) }
        if let draw = node.draw { paint(node, draw, into: context) }
        if node.floorsLiftedInput { context.inputFloors.append(context.inputMark()) }
        let focusViewport = node.scrollFocusOffset.flatMap { setOffset in
            node.children.first.map { FocusViewport(rect: node.frame, content: $0.frame, setOffset: setOffset) }
        }
        if let focusViewport { context.focusViewports.append(focusViewport) }
        for child in node.children {
            render(child, into: context)
        }
        if focusViewport != nil { context.focusViewports.removeLast() }
        if node.floorsLiftedInput { context.inputFloors.removeLast() }
        if let target = node.midiLearn { context.addMIDILearnTarget(node.frame, target) }
        // Inner controls must receive a drag before an enclosing scroll view.
        if let gesture = node.dragGesture {
            context.addDragGesture(node.frame, gesture: gesture)
        }
        if let scroll = node.scrollRegion {
            context.addScrollRegion(node.frame, axis: scroll.axis, action: scroll.action)
        }
        if let gesture = node.longPressGesture {
            context.addLongPressGesture(node.frame, gesture: gesture)
        }
        if let gesture = node.pressGesture {
            context.addPressGesture(node.frame, gesture: gesture)
        }
        if let spec = node.dragSource { context.addDragSource(node.frame, spec) }
        if let spec = node.dropTarget { context.addDropTarget(node.frame, spec) }
        if let spec = node.contextMenu { context.addContextMenu(node.frame, spec) }
        if let spec = node.shortcut { context.addShortcut(spec) }
        if let action = node.tapGesture, node.tapGestureAfterChildren {
            context.addTapGesture(node.frame, id: node.tapGestureID, label: node.tapGestureLabel, action: action)
        }
        if let liftMark, let floor = context.inputFloors.last { context.liftInput(since: liftMark, to: floor) }
        if layerShader != nil {
            (context.canvas as? LayerShaderSink)?.endLayerShader()
        }
        if node.clipsToBounds { context.canvas.popClip() }
        if transformed { context.canvas.popTransform() }
    }

    // MARK: painting kept

    /// Paints a kept subtree from what it painted before when that still holds: the commands as made, and every draw
    /// that reads live data drawn again where it stood. Otherwise walks it, and keeps what it painted.
    private static func paintKept(_ node: LayoutNode, _ sink: any PaintRecordingSink, into context: RenderContext) {
        guard let key = sink.recordingKey, let around = context.paintSurroundings else {
            walk(node, into: context)
            return
        }
        if let record = node.paintRecord, record.key == key, record.surroundings == around {
            guard let input = record.input else {
                walk(node, into: context)
                return
            }
            if replay(record, input, sink, into: context) { return }
        }
        let recorder = PaintRecorder(since: sink.commandCount, mark: context.paintMark())
        let liftedAround = context.liftedTo
        context.liftedTo = nil
        context.recorders.append(recorder)
        walk(node, into: context)
        context.recorders.removeLast()
        recorder.cut(at: sink.commandCount, sink)
        // A lift inside that moved targets in front of the subtree changed what was painted before it.
        let liftedOut = context.liftedBefore(recorder.mark)
        context.liftedTo = RenderContext.lowest(liftedAround, context.liftedTo)
        node.paintRecord = PaintRecord(key: key, surroundings: around, pieces: recorder.pieces,
                                       input: recorder.broken || liftedOut ? nil : context.input(since: recorder.mark))
    }

    /// Says whether the record held: a draw that adds input now, or one gone, undoes what was painted from it.
    private static func replay(_ record: PaintRecord, _ input: RenderContext.PaintInput, _ sink: any PaintRecordingSink,
                               into context: RenderContext) -> Bool {
        let start = sink.commandCount, mark = context.paintMark()
        let outer = context.recorders.map { ($0, $0.pieces.count, $0.since, $0.broken) }
        var held = true
        for piece in record.pieces {
            switch piece {
            case .commands(let commands):
                sink.append(recorded: commands)
            case .draw(let drawn, let state):
                guard let draw = drawn.draw else { held = false; break }
                let before = context.paintMark()
                sink.drawing(as: state) { paintLive(drawn, draw, into: context) }
                if context.added(since: before) { held = false }
            }
            if !held { break }
        }
        guard held else {
            sink.removeCommands(from: start)
            context.remove(since: mark)
            for (recorder, pieces, since, broken) in outer {
                recorder.pieces.removeSubrange(pieces...); recorder.since = since; recorder.broken = broken
            }
            return false
        }
        context.add(input)
        sink.replayed()
        return true
    }

    /// A draw that reads live data: a record being made around it keeps the commands before it and a place to draw it again.
    private static func paintLive(_ node: LayoutNode, _ draw: (Rect, RenderContext) -> Void, into context: RenderContext) {
        guard !context.recorders.isEmpty, let sink = context.canvas as? any PaintRecordingSink else {
            draw(node.frame, context)
            return
        }
        let state = sink.drawingStateToken, before = context.paintMark()
        for recorder in context.recorders {
            recorder.cut(at: sink.commandCount, sink)
            recorder.pieces.append(.draw(node, state: state))
        }
        draw(node.frame, context)
        // Input added while drawing is part of the draw: it cannot be added again in one piece with the rest.
        let added = context.added(since: before), count = sink.commandCount
        for recorder in context.recorders {
            if added { recorder.broken = true }
            recorder.since = count
        }
    }

    private static func paint(_ node: LayoutNode, _ draw: (Rect, RenderContext) -> Void, into context: RenderContext) {
        let drawStart = XViewProfiler.start()
        if node.drawIsStatic, let sink = context.canvas as? any StaticDrawingSink {
            let frame = node.frame
            sink.drawStatic(cache: &node.staticDrawingCache, frame: frame) {
                draw(frame, context)
            }
        } else {
            paintLive(node, draw, into: context)
        }
        if drawStart != 0 { XViewProfiler.record("draw", type: String(reflecting: type(of: node.layout)), startedAt: drawStart) }
    }
}

/// What a kept subtree painted: its commands in pieces with the draws that read live data between them, and what it added
/// to the walk's lists. With no input it is walked every frame.
final class PaintRecord {
    enum Piece {
        case commands(AnyObject)
        case draw(LayoutNode, state: AnyObject)
    }

    let key: AnyHashable
    let surroundings: RenderContext.PaintSurroundings
    let pieces: [Piece]
    let input: RenderContext.PaintInput?

    init(key: AnyHashable, surroundings: RenderContext.PaintSurroundings, pieces: [Piece], input: RenderContext.PaintInput?) {
        self.key = key; self.surroundings = surroundings; self.pieces = pieces; self.input = input
    }
}

/// A record being made while its subtree is walked.
final class PaintRecorder {
    var pieces: [PaintRecord.Piece] = []
    /// Where the commands not yet kept begin.
    var since: Int
    let mark: RenderContext.PaintMark
    /// Something inside cannot be painted again from a record.
    var broken = false

    init(since: Int, mark: RenderContext.PaintMark) { self.since = since; self.mark = mark }

    func cut(at count: Int, _ sink: any PaintRecordingSink) {
        if count > since { pieces.append(.commands(sink.commands(from: since, to: count))) }
        since = count
    }
}
