import Foundation
import Testing
import XShader
@testable import XRender

// MARK: - Transform2D

@Test func transformComposesLikeCoreGraphics() {
    let t = Transform2D.identity
        .translatedBy(x: 10, y: 20)
        .scaledBy(x: 2, y: 2)
    // scale first (local), then translate: (1,1) -> (2,2) -> (12,22)
    let p = t.apply(RenderPoint(x: 1, y: 1))
    #expect(abs(p.x - 12) < 1e-4)
    #expect(abs(p.y - 22) < 1e-4)
}

@Test func rotationQuarterTurn() {
    let p = Transform2D.rotation(.pi / 2).apply(RenderPoint(x: 1, y: 0))
    #expect(abs(p.x) < 1e-4)
    #expect(abs(p.y - 1) < 1e-4)
}

// MARK: - ShapeMesher

@Test func triangleMeshPassesThroughWithTransform() {
    let cmd = ShapeCommand(
        geometry: .triangles([0, 0, 1, 0, 0, 1]),
        color: .white,
        transform: .translation(x: 5, y: 5)
    )
    let m = ShapeMesher.mesh(cmd)
    #expect(m.count == 18)              // 3 verts * 6 floats
    #expect(m[0] == 5 && m[1] == 5)     // (0,0) -> (5,5)
}

@Test func polygonTriangulatesToNMinusTwoTriangles() {
    let square = [
        RenderPoint(x: 0, y: 0), RenderPoint(x: 10, y: 0),
        RenderPoint(x: 10, y: 10), RenderPoint(x: 0, y: 10),
    ]
    let m = ShapeMesher.mesh(ShapeCommand(geometry: .polygon(points: square), color: .white))
    #expect(m.count == 2 * 3 * 6)
}

@Test func concavePolygonTriangulates() {
    // Arrow / chevron — has one reflex vertex.
    let chevron = [
        RenderPoint(x: 0, y: 0), RenderPoint(x: 10, y: 5), RenderPoint(x: 0, y: 10),
        RenderPoint(x: 4, y: 5),
    ]
    let m = ShapeMesher.mesh(ShapeCommand(geometry: .polygon(points: chevron), color: .white))
    #expect(m.count == 2 * 3 * 6)       // 4 verts -> 2 triangles
}

@Test func meshingIsDeterministic() {
    let cmd = ShapeCommand(geometry: .circle(center: RenderPoint(x: 5, y: 5), radius: 4), color: .cyan)
    #expect(ShapeMesher.mesh(cmd) == ShapeMesher.mesh(cmd))
}

// MARK: - SceneCompiler

@Test func x3dRecordsTheEnclosingClip() throws {
    let size = RenderSize(width: 100, height: 100)
    let clip = RenderRect(x: 10, y: 20, width: 30, height: 40)
    var builder = SceneBuilder(size: size)
    builder.clipped(to: clip) { canvas in
        canvas.beginX3D(in: RenderRect(x: 0, y: 0, width: 100, height: 100))
        canvas.endX3D()
    }
    guard case .x3d(let view) = try #require(builder.scene.commands.first) else { Issue.record("Expected X3D"); return }
    #expect(view.clip == clip)
    let frame = SceneCompiler.compile(builder.scene, canvas: size, framebuffer: size)
    #expect(frame.x3d.first?.clip == PixelRect(x: 10, y: 20, width: 30, height: 40))
}

@Test func hairlinesPreserveOrderAndProduceSegments() {
    let size = RenderSize(width: 100, height: 100)
    var scene = Scene()
    scene.append(square(.ui))
    scene.append(.shape(ShapeCommand(geometry: .hairline(points: [.init(x: 0, y: 0), .init(x: 50, y: 0), .init(x: 50, y: 50)], closed: true), color: .cyan)))
    scene.append(square(.ui))
    let frame = SceneCompiler.compile(scene, canvas: size, framebuffer: size)
    #expect(frame.draws.count == 3)
    guard case .lines(let range, _) = frame.draws[1] else { Issue.record("Expected lines"); return }
    #expect(range.count == 6)
    #expect(Array(frame.shapeVertices[(range.lowerBound * 6)..<(range.lowerBound * 6 + 2)]) == [-1, 1])
}

@Test func cachedStrokesMatchUncachedAfterSceneAndSizeChanges() {
    let cache = SceneShapeCache()
    let canvas = RenderSize(width: 100, height: 100)
    var framebuffer = canvas
    func stroke(_ x: Float, _ color: RenderColor = .white) -> DrawCommand {
        .shape(ShapeCommand(geometry: .stroke(points: [.init(x: x, y: 5), .init(x: 50, y: 80)], width: 2, closed: false), color: color))
    }
    func check(_ commands: [DrawCommand]) {
        var scene = Scene()
        for command in commands { scene.append(command) }
        let expected = SceneCompiler.compile(scene, canvas: canvas, framebuffer: framebuffer)
        let actual = SceneCompiler.compile(scene, canvas: canvas, framebuffer: framebuffer, shapeCache: cache)
        #expect(actual == expected)
    }
    check([stroke(1), stroke(10)])
    check([stroke(1), stroke(10)])
    check([stroke(10), stroke(1, .cyan)])
    check([stroke(1, .cyan)])
    framebuffer = RenderSize(width: 300, height: 200)
    check([stroke(1, .cyan)])
    check([])
    check([stroke(1)])
}

@Test func cachedShapesAreFoundPastAShapePutInBeforeThem() {
    let cache = SceneShapeCache()
    let canvas = RenderSize(width: 100, height: 100)
    func box(_ x: Float) -> DrawCommand {
        .shape(ShapeCommand(geometry: .rect(RenderRect(x: x, y: 5, width: 8, height: 8), corner: 2), color: .white))
    }
    let line = DrawCommand.shape(ShapeCommand(geometry: .stroke(points: [.init(x: 1, y: 1), .init(x: 9, y: 30)], width: 2, closed: false),
                                              color: .white))
    func check(_ commands: [DrawCommand], hits: Int) {
        let scene = Scene(commands: commands)
        #expect(SceneCompiler.compile(scene, canvas: canvas, framebuffer: canvas, shapeCache: cache)
                == SceneCompiler.compile(scene, canvas: canvas, framebuffer: canvas))
        #expect(cache.hits == hits)
    }
    check([box(1), box(20), line, box(40)], hits: 0)
    // A live bar comes in after the first: every shape after it is still taken from the frame before.
    check([box(1), box(70), box(20), line, box(40)], hits: 4)
    check([box(1), box(20), line, box(40)], hits: 4)
}

private func square(_ layer: RenderLayer, color: RenderColor = .white) -> DrawCommand {
    .shape(ShapeCommand(geometry: .rect(RenderRect(x: 0, y: 0, width: 10, height: 10), corner: 0),
                        color: color, layer: layer))
}

@Test func compilerPreservesSubmissionOrderRegardlessOfLayer() {
    var scene = Scene()
    scene.append(square(.ui, color: RenderColor(1, 0, 0)))
    scene.append(square(.background, color: RenderColor(0, 1, 0)))
    scene.append(square(.actors, color: RenderColor(0, 0, 1)))
    let frame = SceneCompiler.compile(scene, canvas: RenderSize(width: 100, height: 100),
                                      framebuffer: RenderSize(width: 100, height: 100))
    // All shapes, one contiguous run -> a single draw.
    #expect(frame.draws.count == 1)
    if case .shapes(let range, _) = frame.draws[0] {
        #expect(range == 0..<18)       // 3 rects * 6 verts
    } else {
        Issue.record("expected a shapes draw")
    }
    // A rectangle emits six vertices. Colour is interleaved after x/y, so the
    // first vertex of each rectangle proves the compiler retained submission
    // order instead of sorting by RenderLayer.
    #expect(Array(frame.shapeVertices[2..<6]) == [1, 0, 0, 1])
    #expect(Array(frame.shapeVertices[38..<42]) == [0, 1, 0, 1])
    #expect(Array(frame.shapeVertices[74..<78]) == [0, 0, 1, 1])
}

@Test func spriteBreaksTheShapeRun() {
    var scene = Scene()
    scene.append(square(.background))
    scene.append(.sprite(SpriteCommand(texture: TextureID(1),
                                       destination: RenderRect(x: 0, y: 0, width: 50, height: 50),
                                       layer: .background)))
    scene.append(square(.ui))
    let frame = SceneCompiler.compile(scene, canvas: RenderSize(width: 100, height: 100),
                                      framebuffer: RenderSize(width: 100, height: 100))
    #expect(frame.draws.count == 3)
    guard case .shapes = frame.draws[0] else { Issue.record("0: shapes"); return }
    guard case .sprite(let tex, let r, _) = frame.draws[1] else { Issue.record("1: sprite"); return }
    #expect(tex == TextureID(1))
    #expect(r == 0..<6)                 // one quad
    guard case .shapes = frame.draws[2] else { Issue.record("2: shapes"); return }
}

@Test func clipChangeSplitsShapeDraws() {
    var scene = Scene()
    scene.append(square(.ui))
    scene.append(.shape(ShapeCommand(
        geometry: .rect(RenderRect(x: 0, y: 0, width: 10, height: 10), corner: 0),
        color: .white, layer: .ui, clip: RenderRect(x: 0, y: 0, width: 5, height: 5))))
    let frame = SceneCompiler.compile(scene, canvas: RenderSize(width: 100, height: 100),
                                      framebuffer: RenderSize(width: 200, height: 200))
    #expect(frame.draws.count == 2)
    if case .shapes(_, let scissor) = frame.draws[1] {
        #expect(scissor == PixelRect(x: 0, y: 0, width: 10, height: 10))   // 5pt * 2x dpr
    } else {
        Issue.record("expected scissored shapes")
    }
}

@Test func clipEdgesFallOnTheNearestPixel() {
    // A list whose top edge lies between two pixels: a row scrolled under it must not show a pixel above it.
    var scene = Scene()
    scene.append(square(.ui))
    scene.append(.shape(ShapeCommand(
        geometry: .rect(RenderRect(x: 0, y: 0, width: 10, height: 10), corner: 0),
        color: .white, layer: .ui, clip: RenderRect(x: 3, y: 47.6, width: 20, height: 40.5))))
    let frame = SceneCompiler.compile(scene, canvas: RenderSize(width: 100, height: 100),
                                      framebuffer: RenderSize(width: 100, height: 100))
    guard case .shapes(_, let scissor) = frame.draws[1] else { Issue.record("expected scissored shapes"); return }
    // 47.6 -> 48 (not 47); the bottom edge 88.1 -> 88, so the height is 40.
    #expect(scissor == PixelRect(x: 3, y: 48, width: 20, height: 40))
}

@Test func ndcConversionPutsOriginTopLeft() {
    var scene = Scene()
    scene.append(.shape(ShapeCommand(
        geometry: .triangles([0, 0, 100, 0, 0, 100]), color: .white, layer: .ui)))
    let frame = SceneCompiler.compile(scene, canvas: RenderSize(width: 100, height: 100),
                                      framebuffer: RenderSize(width: 100, height: 100))
    // logical (0,0) -> NDC (-1, 1)
    #expect(abs(frame.shapeVertices[0] - -1) < 1e-4)
    #expect(abs(frame.shapeVertices[1] - 1) < 1e-4)
}

@Test func spriteVerticesCarryUVs() {
    var scene = Scene()
    scene.append(.sprite(SpriteCommand(texture: TextureID(7),
                                       destination: RenderRect(x: 0, y: 0, width: 100, height: 100),
                                       layer: .background)))
    let frame = SceneCompiler.compile(scene, canvas: RenderSize(width: 100, height: 100),
                                      framebuffer: RenderSize(width: 100, height: 100))
    #expect(frame.spriteVertices.count == 6 * 8)      // 2 tris * 8 floats
    // first vertex: pos(-1,1) uv(0,0)
    #expect(abs(frame.spriteVertices[2] - 0) < 1e-4)
    #expect(abs(frame.spriteVertices[3] - 0) < 1e-4)
}

@Test func aSpriteShowsThePartOfItsTextureItNames() {
    var scene = Scene()
    scene.append(.sprite(SpriteCommand(texture: TextureID(7), destination: RenderRect(x: 0, y: 0, width: 100, height: 100),
                                       source: RenderRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25), layer: .background)))
    let frame = SceneCompiler.compile(scene, canvas: RenderSize(width: 100, height: 100), framebuffer: RenderSize(width: 100, height: 100))
    // Corners in the order drawn: top left, top right, bottom right; then top left, bottom right, bottom left.
    let uvs = (0..<6).map { (frame.spriteVertices[$0 * 8 + 2], frame.spriteVertices[$0 * 8 + 3]) }
    let want: [(Float, Float)] = [(0.25, 0.5), (0.75, 0.5), (0.75, 0.75), (0.25, 0.5), (0.75, 0.75), (0.25, 0.75)]
    for (got, wanted) in zip(uvs, want) {
        #expect(abs(got.0 - wanted.0) < 1e-5 && abs(got.1 - wanted.1) < 1e-5)
    }
}

@Test func textUsesGlyphAtlasWhenFontBookHasTheRole() {
    let atlas = FontAtlas(
        texture: TextureID(61), atlasWidth: 256, atlasHeight: 128, pixelSize: 64,
        ascent: 50, descent: 14, lineHeight: 70,
        glyphs: [
            "A": GlyphBox(x: 0, y: 0, w: 40, h: 44, advance: 44, left: 2, top: 44),
            "H": GlyphBox(x: 40, y: 0, w: 40, h: 44, advance: 44, left: 2, top: 44),
        ])
    let book = FontBook(atlases: [.ui: atlas])
    var scene = Scene()
    scene.append(.text(TextCommand(string: "AH", origin: RenderPoint(x: 10, y: 10), scale: 2, color: .white, font: .ui)))

    let withAtlas = SceneCompiler.compile(scene, canvas: RenderSize(width: 200, height: 200),
                                          framebuffer: RenderSize(width: 200, height: 200), fonts: book)
    #expect(withAtlas.fontVertices.count == 2 * 6 * 14)    // 2 glyphs, 2 tris, 14 floats
    #expect(withAtlas.spriteVertices.isEmpty)
    #expect(withAtlas.shapeVertices.isEmpty)               // nothing went to the vector path
    if case .font(let tex, _, _) = withAtlas.draws.first { #expect(tex == TextureID(61)) } else { Issue.record("expected a font draw") }

    // no FontBook → falls back to the vector font (shape vertices, no sprites)
    let vector = SceneCompiler.compile(scene, canvas: RenderSize(width: 200, height: 200),
                                       framebuffer: RenderSize(width: 200, height: 200))
    #expect(vector.spriteVertices.isEmpty)
    #expect(vector.fontVertices.isEmpty)
    #expect(!vector.shapeVertices.isEmpty)
}

@Test func atlasTextWithOutlineRemainsOneDraw() {
    let atlas = FontAtlas(
        texture: TextureID(61), atlasWidth: 256, atlasHeight: 128, pixelSize: 64,
        ascent: 50, descent: 14, lineHeight: 70,
        glyphs: ["A": GlyphBox(x: 0, y: 0, w: 40, h: 44, advance: 44, left: 2, top: 44)])
    let book = FontBook(atlases: [.ui: atlas])
    var scene = Scene()
    scene.append(.text(TextCommand(string: "A", origin: RenderPoint(x: 10, y: 10), scale: 2,
                                   color: .white, outline: 3, outlineColor: .black, font: .ui)))
    let frame = SceneCompiler.compile(scene, canvas: RenderSize(width: 100, height: 100),
                                      framebuffer: RenderSize(width: 100, height: 100), fonts: book)
    #expect(frame.draws.count == 1)
    #expect(frame.fontVertices.count == 6 * 14)
    // The final per-vertex float is a responsive, cap-height-relative stroke.
    #expect(abs(frame.fontVertices[12] - 2.8) < 0.001)
}

@Test func cachedTextMatchesUncachedAcrossVertexOffsetsAndFontChanges() {
    let cache = SceneTextCache()
    let canvas = RenderSize(width: 100, height: 100)
    let clip = RenderRect(x: 5, y: 5, width: 40, height: 40)
    var framebuffer = RenderSize(width: 200, height: 100)
    var fit = true
    func page(_ character: Character, texture: UInt32) -> FontAtlas {
        FontAtlas(texture: TextureID(texture), atlasWidth: 256, atlasHeight: 128, pixelSize: 64,
                  ascent: 50, descent: 14, lineHeight: 70, glyphs: [
                    character: GlyphBox(x: 8, y: 6, w: 40, h: 44, advance: 44, left: 2, top: 44)
                  ])
    }
    let a = page("A", texture: 61)
    let b = page("B", texture: 62)
    var fonts: FontBook? = FontBook(atlases: [.ui: a], sized: [.ui: [a, b]])
    func text(_ string: String, color: RenderColor = .white) -> DrawCommand {
        .text(TextCommand(string: string, origin: RenderPoint(x: 10, y: 10), scale: 2,
                          color: color, centeredWidth: 80, clip: clip))
    }
    func check(_ leading: String, trailingColor: RenderColor = .white, hits: Int) {
        let scene = Scene(commands: [text(leading), square(.ui), text("AB", color: trailingColor), text("7")])
        let expected = SceneCompiler.compile(scene, canvas: canvas, framebuffer: framebuffer, fit: fit, fonts: fonts)
        let actual = SceneCompiler.compile(scene, canvas: canvas, framebuffer: framebuffer, fit: fit,
                                           fonts: fonts, textCache: cache)
        #expect(actual == expected)
        #expect(cache.hits == hits)
        #expect(cache.misses == 3 - hits)
    }
    check("A", hits: 0)
    check("A", hits: 3)
    check("AAA", hits: 2)
    check("AAA", trailingColor: .cyan, hits: 2)
    framebuffer = RenderSize(width: 400, height: 200)
    check("AAA", trailingColor: .cyan, hits: 0)
    fit = false
    check("AAA", trailingColor: .cyan, hits: 0)
    fonts?.sized[.ui] = [a, page("B", texture: 63)]
    check("AAA", trailingColor: .cyan, hits: 0)
    fonts = nil
    check("AAA", trailingColor: .cyan, hits: 0)
    check("AAA", trailingColor: .cyan, hits: 3)
}

// MARK: - SceneBuilder

@Test func builderLayerScopingRestores() {
    var b = SceneBuilder(size: RenderSize(width: 100, height: 100))
    b.circle(center: RenderPoint(x: 1, y: 1), radius: 1, color: .white)          // .ui default
    b.inLayer(.actors) { $0.circle(center: RenderPoint(x: 2, y: 2), radius: 1, color: .white) }
    b.circle(center: RenderPoint(x: 3, y: 3), radius: 1, color: .white)          // back to .ui
    #expect(b.scene.commands.map(\.layer) == [.ui, .actors, .ui])
}

@Test func builderMeshAppliesPoseThenAmbientTransform() {
    var b = SceneBuilder(size: RenderSize(width: 100, height: 100))
    b.transformed(by: .translation(x: 10, y: 0)) {
        $0.mesh([0, 0, 1, 0, 0, 1], color: .white, pose: .translation(x: 1, y: 2), layer: .actors)
    }
    guard case .shape(let s) = b.scene.commands[0] else { Issue.record("shape"); return }
    let p = s.transform.apply(RenderPoint(x: 0, y: 0))
    #expect(p.x == 11 && p.y == 2)
}

@Test func builderTextSizeCentersBothAxes() {
    var b = SceneBuilder(size: RenderSize(width: 100, height: 100))
    b.text("label", at: RenderPoint(x: 10, y: 20), scale: 1, color: .white,
            centeredIn: RenderSize(width: 80, height: 40))
    guard case .text(let command) = b.scene.commands[0] else {
        Issue.record("text")
        return
    }
    #expect(command.centeredWidth == 80)
    #expect(command.centeredHeight == 40)
}

@Test func builderRecordsStaticShaderMaterialAndResolvesItsRect() {
    let key = ShaderAssetKey("surface.test")!
    let parameters = ShaderParameterValues(values: [
        "amount": .float(0.75),
        "tint": .color(ShaderColor(red: 0.1, green: 0.2, blue: 0.3)),
    ])
    var b = SceneBuilder(size: RenderSize(width: 100, height: 50))
    b.material(key, texture: TextureID(42), in: RenderRect(x: 10, y: 5, width: 20, height: 10),
               parameters: parameters, layer: .vfx)

    guard case .material(let command) = b.scene.commands[0] else {
        Issue.record("material")
        return
    }
    #expect(command.asset == key)
    #expect(command.texture == TextureID(42))
    #expect(command.rect == RenderRect(x: 10, y: 5, width: 20, height: 10))
    #expect(command.parameters == parameters)
    #expect(command.layer == .vfx)

    let frame = SceneCompiler.compile(
        b.scene,
        canvas: RenderSize(width: 100, height: 50),
        framebuffer: RenderSize(width: 200, height: 100)
    )
    #expect(frame.draws == [.material(index: 0)])
    #expect(frame.materials == [CompiledMaterialCommand(
        asset: key, texture: TextureID(42),
        rect: PixelRect(x: 20, y: 10, width: 40, height: 20),
        parameters: parameters, layer: .vfx
    )])
}

@Test func compiledMaterialKeepsOrderWithOtherDrawsWhileRendererSupportIsDeferred() {
    let key = ShaderAssetKey("surface.test")!
    var scene = Scene()
    scene.append(.sprite(SpriteCommand(
        texture: TextureID(1), destination: RenderRect(x: 0, y: 0, width: 10, height: 10), layer: .ui)))
    scene.append(.material(StaticShaderMaterialCommand(
        asset: key, texture: TextureID(2), rect: RenderRect(x: 10, y: 0, width: 10, height: 10), layer: .ui)))
    scene.append(.sprite(SpriteCommand(
        texture: TextureID(3), destination: RenderRect(x: 20, y: 0, width: 10, height: 10), layer: .ui)))

    let frame = SceneCompiler.compile(scene, canvas: RenderSize(width: 100, height: 100),
                                      framebuffer: RenderSize(width: 100, height: 100))
    #expect(frame.materials.count == 1)
    #expect(frame.draws.count == 3)
    guard case .sprite(let first, _, _) = frame.draws[0] else { Issue.record("first sprite"); return }
    #expect(first == TextureID(1))
    #expect(frame.draws[1] == .material(index: 0))
    guard case .sprite(let last, _, _) = frame.draws[2] else { Issue.record("last sprite"); return }
    #expect(last == TextureID(3))
}

// MARK: - Strokes lay down no overlap

/// Summed area of the triangles in a mesh of `x, y, r, g, b, a` vertices.
private func meshArea(_ mesh: [Float]) -> Float {
    var total: Float = 0
    var i = 0
    while i + 17 < mesh.count {
        let ax = mesh[i], ay = mesh[i + 1], bx = mesh[i + 6], by = mesh[i + 7], cx = mesh[i + 12], cy = mesh[i + 13]
        total += abs((bx - ax) * (cy - ay) - (cx - ax) * (by - ay)) / 2
        i += 18
    }
    return total
}

@Test func aClosedStrokeCoversItsRingOnce() {
    // A translucent stroke is only even if no piece is drawn twice: the triangles add up to the ring and no more.
    let radius: Float = 40, width: Float = 6, count = 64
    let ring = (0..<count).map { i -> RenderPoint in
        let a = Float(i) / Float(count) * 2 * .pi
        return RenderPoint(x: 50 + cos(a) * radius, y: 50 + sin(a) * radius)
    }
    let mesh = ShapeMesher.mesh(ShapeCommand(geometry: .stroke(points: ring, width: width, closed: true), color: .white))
    let expected = 2 * .pi * radius * width
    #expect(abs(meshArea(mesh) - expected) / expected < 0.02, "area \(meshArea(mesh)) vs ring \(expected)")
}

@Test func aRoundedRectBorderCoversItsRingOnce() {
    // The same, with the corner arcs a rounded rectangle's border is made of.
    let r: Float = 12, w: Float = 100, h: Float = 60
    var points: [RenderPoint] = []
    for (center, start) in [(RenderPoint(x: r, y: r), Float.pi), (RenderPoint(x: w - r, y: r), -Float.pi / 2),
                            (RenderPoint(x: w - r, y: h - r), 0), (RenderPoint(x: r, y: h - r), Float.pi / 2)] {
        for i in 0...8 {
            let a = start + Float(i) / 8 * (.pi / 2)
            points.append(RenderPoint(x: center.x + cos(a) * r, y: center.y + sin(a) * r))
        }
    }
    let width: Float = 4
    let mesh = ShapeMesher.mesh(ShapeCommand(geometry: .stroke(points: points, width: width, closed: true), color: .white))
    // Perimeter of the rounded rectangle times the width (the polygon is a little shorter than the true arc).
    let perimeter = 2 * (w - 2 * r) + 2 * (h - 2 * r) + 2 * .pi * r
    #expect(abs(meshArea(mesh) - perimeter * width) / (perimeter * width) < 0.03)
}

@Test func anOpenStrokeEndsInHalfDiscsAndNothingFolds() {
    let line = [RenderPoint(x: 0, y: 0), RenderPoint(x: 100, y: 0)]
    let mesh = ShapeMesher.mesh(ShapeCommand(geometry: .stroke(points: line, width: 10, closed: false), color: .white))
    // A 100 x 10 bar plus a half disc of radius 5 at each end.
    let expected: Float = 100 * 10 + .pi * 25
    #expect(abs(meshArea(mesh) - expected) / expected < 0.03)
    let xs = stride(from: 0, to: mesh.count, by: 6).map { mesh[$0] }
    #expect(xs.min()! < -4.5 && xs.max()! > 104.5)
}
