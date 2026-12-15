import Foundation

/// What of the screen a scene changes from the scene drawn before it: nothing, some places, or all of it.
public enum SceneChange: Equatable, Sendable {
    case none
    /// The places, in the scenes' own coordinates, where something was drawn before or is drawn now that is not the same.
    case areas([RenderRect])
    case all

    /// Commands are matched in their order; one that is added, taken away or changed marks where it was and where it is.
    /// A texture named in `refreshed` was given new contents, so whatever shows it changed; a refreshed texture no sprite
    /// shows (a font atlas) changes the whole screen. So does a command whose look moves on its own (a shader layer, 3D).
    /// `textWidth` measures a line of text as it will be drawn.
    public static func between(_ before: Scene?, _ after: Scene, refreshed: Set<TextureID> = [],
                               textWidth: (TextCommand) -> Float) -> SceneChange {
        guard let before, before.background == after.background, before.postIntensity == after.postIntensity,
              before.authoringCanvas == after.authoringCanvas, before.shaderRegions == after.shaderRegions,
              !before.commands.contains(where: \.movesOnItsOwn), !after.commands.contains(where: \.movesOnItsOwn) else { return .all }
        var changed: [DrawCommand] = []
        let old = before.commands, new = after.commands
        var i = 0, j = 0
        // How far ahead a command added or taken away is looked for before both are taken as changed.
        let reach = 16
        while i < old.count, j < new.count {
            if old[i] == new[j] { i += 1; j += 1; continue }
            var resumed = false
            for step in 1...reach {
                if j + step < new.count, new[j + step] == old[i] {
                    changed.append(contentsOf: new[j..<(j + step)]); j += step; resumed = true; break
                }
                if i + step < old.count, old[i + step] == new[j] {
                    changed.append(contentsOf: old[i..<(i + step)]); i += step; resumed = true; break
                }
            }
            if !resumed { changed.append(old[i]); changed.append(new[j]); i += 1; j += 1 }
        }
        changed.append(contentsOf: old[i...])
        changed.append(contentsOf: new[j...])
        if !refreshed.isEmpty {
            var shown = Set<TextureID>()
            for command in new {
                guard case .sprite(let sprite) = command, refreshed.contains(sprite.texture) else { continue }
                shown.insert(sprite.texture)
                changed.append(command)
            }
            if shown != refreshed { return .all }
        }
        guard !changed.isEmpty else { return .none }
        var areas: [RenderRect] = []
        for command in changed {
            guard let bounds = command.bounds(textWidth: textWidth) else { return .all }
            if bounds.width > 0, bounds.height > 0 { areas.append(bounds) }
        }
        return areas.isEmpty ? .none : .areas(areas)
    }

    /// How much of `canvas` it covers, from 0 to 1, counted on a grid of `cell`-sized squares.
    public func fraction(of canvas: RenderSize, cell: Float = 8) -> Double {
        switch self {
        case .none: return 0
        case .all: return 1
        case .areas(let areas):
            let columns = max(1, Int((canvas.width / cell).rounded(.up))), rows = max(1, Int((canvas.height / cell).rounded(.up)))
            // The areas in whole cells; the cells they cover are counted between their edges, not one by one.
            let boxes: [(x0: Int, x1: Int, y0: Int, y1: Int)] = areas.compactMap { area in
                let x0 = max(0, Int(area.x / cell)), x1 = min(columns, Int(((area.x + area.width) / cell).rounded(.up)))
                let y0 = max(0, Int(area.y / cell)), y1 = min(rows, Int(((area.y + area.height) / cell).rounded(.up)))
                return x0 < x1 && y0 < y1 ? (x0, x1, y0, y1) : nil
            }
            let xs = Array(Set(boxes.flatMap { [$0.x0, $0.x1] })).sorted(), ys = Array(Set(boxes.flatMap { [$0.y0, $0.y1] })).sorted()
            var covered = 0
            for i in xs.indices.dropLast() {
                for j in ys.indices.dropLast() where boxes.contains(where: { $0.x0 <= xs[i] && xs[i + 1] <= $0.x1 && $0.y0 <= ys[j] && ys[j + 1] <= $0.y1 }) {
                    covered += (xs[i + 1] - xs[i]) * (ys[j + 1] - ys[j])
                }
            }
            return Double(covered) / Double(columns * rows)
        }
    }
}

extension DrawCommand {
    var movesOnItsOwn: Bool {
        switch self {
        case .shaderLayer, .x3d: true
        default: false
        }
    }

    /// Where it can put paint, with a point or two around it for smoothed edges; nil when that is not known.
    func bounds(textWidth: (TextCommand) -> Float) -> RenderRect? {
        switch self {
        case .shape(let shape):
            let box: RenderRect
            switch shape.geometry {
            case .rect(let rect, _), .verticalGradient(let rect, _, _): box = rect
            case .circle(let center, let radius): box = RenderRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            case .ellipse(let center, let rx, let ry): box = RenderRect(x: center.x - rx, y: center.y - ry, width: rx * 2, height: ry * 2)
            case .stroke(let points, let width, _): box = Self.box(points).outset(width / 2 + 1)
            case .hairline(let points, _): box = Self.box(points).outset(1)
            case .polygon(let points): box = Self.box(points)
            case .triangles(let xy): box = Self.box(stride(from: 0, to: xy.count - 1, by: 2).map { RenderPoint(x: xy[$0], y: xy[$0 + 1]) })
            }
            return Self.place(box, shape.transform, shape.clip, pad: 2)
        case .sprite(let sprite):
            return Self.place(sprite.destination, sprite.transform, sprite.clip, pad: 1)
        case .text(let text):
            let width = textWidth(text)
            let height = text.centeredHeight ?? text.scale * 10
            let box = RenderRect(x: text.origin.x, y: text.origin.y, width: max(width, text.centeredWidth ?? 0), height: height)
            return Self.place(box, text.transform, text.clip, pad: text.scale * 2 + text.outline + 2)
        case .laserPreview(let laser):
            return Self.place(laser.rect, .identity, laser.clip, pad: 1)
        case .material(let material):
            return Self.place(material.rect, .identity, nil, pad: 1)
        case .shaderLayer, .x3d:
            return nil
        }
    }

    private static func box(_ points: [RenderPoint]) -> RenderRect {
        guard let first = points.first else { return RenderRect(x: 0, y: 0, width: 0, height: 0) }
        var low = first, high = first
        for point in points {
            low.x = min(low.x, point.x); low.y = min(low.y, point.y)
            high.x = max(high.x, point.x); high.y = max(high.y, point.y)
        }
        return RenderRect(x: low.x, y: low.y, width: high.x - low.x, height: high.y - low.y)
    }

    private static func place(_ rect: RenderRect, _ transform: Transform2D, _ clip: RenderRect?, pad: Float) -> RenderRect {
        var placed = rect
        if transform != .identity {
            placed = box([RenderPoint(x: rect.x, y: rect.y), RenderPoint(x: rect.x + rect.width, y: rect.y),
                          RenderPoint(x: rect.x, y: rect.y + rect.height), RenderPoint(x: rect.x + rect.width, y: rect.y + rect.height)]
                .map(transform.apply))
        }
        placed = placed.outset(pad)
        guard let clip else { return placed }
        let x0 = max(placed.x, clip.x), y0 = max(placed.y, clip.y)
        let x1 = min(placed.x + placed.width, clip.x + clip.width), y1 = min(placed.y + placed.height, clip.y + clip.height)
        return RenderRect(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0))
    }
}

extension RenderRect {
    func outset(_ by: Float) -> RenderRect { RenderRect(x: x - by, y: y - by, width: width + by * 2, height: height + by * 2) }
}
