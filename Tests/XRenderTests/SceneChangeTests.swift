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
}
