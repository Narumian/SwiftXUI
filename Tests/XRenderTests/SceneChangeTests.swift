import XCTest
@testable import XRender

final class SceneChangeTests: XCTestCase {
    private func box(_ x: Float, _ y: Float, _ width: Float = 10, _ height: Float = 10, color: RenderColor = .white) -> DrawCommand {
        .shape(ShapeCommand(geometry: .rect(RenderRect(x: x, y: y, width: width, height: height), corner: 0), color: color))
    }
    private func scene(_ commands: [DrawCommand]) -> Scene { Scene(commands: commands) }
    private func change(_ before: [DrawCommand]?, _ after: [DrawCommand], refreshed: Set<TextureID> = []) -> SceneChange {
        SceneChange.between(before.map(scene), scene(after), refreshed: refreshed) { $0.scale * Float($0.string.count) }
    }

    func testTheSameSceneChangesNothingAndTheFirstChangesAll() {
        let commands = [box(0, 0), box(20, 0)]
        XCTAssertEqual(change(commands, commands), .none)
        XCTAssertEqual(change(nil, commands), .all)
        var darker = scene(commands)
        darker.background = RenderColor(0, 0, 0, 1)
        XCTAssertEqual(SceneChange.between(scene(commands), darker) { _ in 0 }, .all)
    }

    func testAChangedCommandMarksWhereItWasAndWhereItIs() throws {
        guard case .areas(let areas) = change([box(0, 0), box(50, 50), box(100, 0)], [box(0, 0), box(60, 50), box(100, 0)]) else { return XCTFail() }
        XCTAssertEqual(areas.count, 2)
        XCTAssertEqual(areas.map(\.x).sorted(), [48, 58], "each with two points around it")
    }

    func testACommandAddedOrTakenAwayMarksOnlyItself() {
        let before = [box(0, 0), box(20, 0), box(40, 0), box(60, 0)]
        guard case .areas(let added) = change(before, [box(0, 0), box(20, 0), box(30, 30), box(40, 0), box(60, 0)]) else { return XCTFail() }
        XCTAssertEqual(added.map(\.x), [28])
        guard case .areas(let gone) = change(before, [box(0, 0), box(40, 0), box(60, 0)]) else { return XCTFail() }
        XCTAssertEqual(gone.map(\.x), [18])
    }

    func testARefreshedTextureMarksTheSpritesThatShowItAndOneNoSpriteShowsMarksAll() {
        let sprite = DrawCommand.sprite(SpriteCommand(texture: TextureID(7), destination: RenderRect(x: 100, y: 100, width: 40, height: 20)))
        guard case .areas(let areas) = change([box(0, 0), sprite], [box(0, 0), sprite], refreshed: [TextureID(7)]) else { return XCTFail() }
        XCTAssertEqual(areas, [RenderRect(x: 99, y: 99, width: 42, height: 22)])
        XCTAssertEqual(change([box(0, 0), sprite], [box(0, 0), sprite], refreshed: [TextureID(8)]), .all, "a font atlas")
    }

    func testAClipBoundsWhatIsMarkedAndTheFractionCountsCoveredSquares() {
        var clipped = ShapeCommand(geometry: .rect(RenderRect(x: 0, y: 0, width: 100, height: 100), corner: 0), color: .white)
        clipped.clip = RenderRect(x: 0, y: 0, width: 16, height: 16)
        let change = change([], [.shape(clipped)])
        XCTAssertEqual(change, .areas([RenderRect(x: 0, y: 0, width: 16, height: 16)]))
        XCTAssertEqual(change.fraction(of: RenderSize(width: 64, height: 64)), 4.0 / 64, accuracy: 0.0001)
        XCTAssertEqual(SceneChange.all.fraction(of: RenderSize(width: 64, height: 64)), 1)
    }

    func testTheFractionCountsEachCoveredSquareOnceWhereAreasOverlap() {
        let canvas = RenderSize(width: 200, height: 120)
        let areas = [RenderRect(x: 3, y: 5, width: 50, height: 40), RenderRect(x: 30, y: 20, width: 60, height: 70),
                     RenderRect(x: 30, y: 20, width: 10, height: 10), RenderRect(x: 150, y: 100, width: 80, height: 80),
                     RenderRect(x: -20, y: -20, width: 30, height: 30)]
        // Square by square, as the count stood before.
        var covered = Set<Int>()
        for area in areas {
            let x0 = max(0, Int(area.x / 8)), x1 = min(25, Int(((area.x + area.width) / 8).rounded(.up)))
            let y0 = max(0, Int(area.y / 8)), y1 = min(15, Int(((area.y + area.height) / 8).rounded(.up)))
            guard x0 < x1, y0 < y1 else { continue }
            for y in y0..<y1 { for x in x0..<x1 { covered.insert(y * 25 + x) } }
        }
        XCTAssertEqual(SceneChange.areas(areas).fraction(of: canvas), Double(covered.count) / Double(25 * 15), accuracy: 1e-12)
    }

    func testPlacesGatheredCoverWhatChangedAndNotWhatLiesBetween() throws {
        func size(_ rects: [PixelRect]) -> Int { rects.reduce(0) { $0 + Int($1.width * $1.height) } }
        // An upright bar and a bar lying at its foot, in squares of 64: a box round both would take 640 by 640.
        let bars = [PixelRect(x: 0, y: 0, width: 64, height: 640), PixelRect(x: 64, y: 576, width: 576, height: 64)]
        let gathered = try XCTUnwrap(SceneCompiler.areas(bars, within: 1024, 1024))
        XCTAssertEqual(gathered.count, 2)
        XCTAssertEqual(size(gathered), 64 * 576 + 640 * 64)

        // Many small ones far apart are joined to a few, and each is still covered.
        let scattered = (0..<40).map { PixelRect(x: UInt32($0 % 8) * 128, y: UInt32($0 / 8) * 128, width: 10, height: 10) }
        let few = try XCTUnwrap(SceneCompiler.areas(scattered, within: 4096, 4096))
        XCTAssertLessThan(few.count, scattered.count)
        for small in scattered {
            XCTAssertTrue(few.contains { $0.x <= small.x && $0.y <= small.y && $0.x + $0.width >= small.x + small.width && $0.y + $0.height >= small.y + small.height })
        }

        XCTAssertNil(SceneCompiler.areas([PixelRect(x: 0, y: 0, width: 1024, height: 600)], within: 1024, 1024), "more than half is all of it")
        XCTAssertEqual(SceneCompiler.areas([], within: 1024, 1024), [])
    }
}
