import Testing
import WGPUKit
import XRender
@testable import XRenderWGPU

/// A frame drawn into a picture that holds the frame before, only where the two differ, shows the same pixels as the frame
/// drawn whole.
struct KeptPictureTests {
    let size = RenderSize(width: 96, height: 64)

    func box(_ x: Float, _ y: Float, _ width: Float, _ height: Float, _ color: RenderColor, corner: Float = 0) -> DrawCommand {
        .shape(ShapeCommand(geometry: .rect(RenderRect(x: x, y: y, width: width, height: height), corner: corner), color: color))
    }

    func scene(_ commands: [DrawCommand], background: Float = 1) -> Scene {
        Scene(background: RenderColor(0.1, 0.1, 0.12, background), commands: commands, postIntensity: 0, authoringCanvas: size)
    }

    func compile(_ scene: Scene, change: SceneChange = .all) -> CompiledFrame {
        SceneCompiler.compile(scene, canvas: size, framebuffer: size, change: change)
    }

    /// A picture the size of the frames, drawn into and read back as the window's pictures are.
    final class Picture {
        let renderer: WGPURenderer, texture: WGPUTexture, view: WGPUTextureView
        init?(_ renderer: WGPURenderer, width: UInt32, height: UInt32) {
            var descriptor = WGPUTextureDescriptor()
            descriptor.usage = WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_CopySrc
            descriptor.dimension = WGPUTextureDimension_2D
            descriptor.size = WGPUExtent3D(width: width, height: height, depthOrArrayLayers: 1)
            descriptor.format = renderer.surfaceFormat
            descriptor.mipLevelCount = 1
            descriptor.sampleCount = 1
            guard let texture = wgpuDeviceCreateTexture(renderer.device, &descriptor) else { return nil }
            guard let view = wgpuTextureCreateView(texture, nil) else { wgpuTextureRelease(texture); return nil }
            self.renderer = renderer; self.texture = texture; self.view = view
        }
        deinit { wgpuTextureViewRelease(view); wgpuTextureRelease(texture) }

        func draw(_ frame: CompiledFrame, areas: [PixelRect]?) -> [UInt8]? {
            renderer.configure(width: frame.framebufferWidth, height: frame.framebufferHeight)
            guard renderer.draw(frame, into: view, width: frame.framebufferWidth, height: frame.framebufferHeight, areas: areas) else { return nil }
            let width = Int(frame.framebufferWidth), height = Int(frame.framebufferHeight)
            let row = (width * 4 + 255) / 256 * 256
            var bufferDescriptor = WGPUBufferDescriptor()
            bufferDescriptor.usage = WGPUBufferUsage_MapRead | WGPUBufferUsage_CopyDst
            bufferDescriptor.size = UInt64(row * height)
            guard let readback = wgpuDeviceCreateBuffer(renderer.device, &bufferDescriptor),
                  let encoder = wgpuDeviceCreateCommandEncoder(renderer.device, nil) else { return nil }
            defer { wgpuBufferRelease(readback); wgpuCommandEncoderRelease(encoder) }
            var source = WGPUTexelCopyTextureInfo()
            source.texture = texture
            source.aspect = WGPUTextureAspect_All
            var destination = WGPUTexelCopyBufferInfo()
            destination.buffer = readback
            destination.layout.bytesPerRow = UInt32(row)
            destination.layout.rowsPerImage = UInt32(height)
            var extent = WGPUExtent3D(width: UInt32(width), height: UInt32(height), depthOrArrayLayers: 1)
            wgpuCommandEncoderCopyTextureToBuffer(encoder, &source, &destination, &extent)
            guard let commands = wgpuCommandEncoderFinish(encoder, nil) else { return nil }
            var submitted: WGPUCommandBuffer? = commands
            withUnsafePointer(to: &submitted) { wgpuQueueSubmit(renderer.queue, 1, $0) }
            wgpuCommandBufferRelease(commands)
            guard renderer.mapSync(readback, size: row * height),
                  let mapped = wgpuBufferGetConstMappedRange(readback, 0, row * height) else { return nil }
            defer { wgpuBufferUnmap(readback) }
            let bytes = mapped.assumingMemoryBound(to: UInt8.self)
            return (0..<height).flatMap { y in Array(UnsafeBufferPointer(start: bytes + y * row, count: width * 4)) }
        }
    }

    @Test func aFrameDrawnOnlyWhereItChangedShowsWhatAFrameDrawnWholeShows() throws {
        let still = box(4, 4, 30, 20, RenderColor(0.2, 0.5, 0.9, 1), corner: 4)
        let under = box(40, 10, 40, 40, RenderColor(0.9, 0.3, 0.2, 1))
        let first = scene([still, under, box(50, 20, 20, 20, RenderColor(1, 1, 1, 0.5), corner: 6)])
        // The half-clear box moves over the red one; a new one comes in over the edge of the blue one.
        let second = scene([still, under, box(56, 26, 20, 20, RenderColor(1, 1, 1, 0.5), corner: 6), box(28, 16, 12, 12, RenderColor(0.2, 0.9, 0.4, 0.7))])

        let renderer = try #require(WGPURenderer(headless: ()))
        let kept = try #require(Picture(renderer, width: 96, height: 64))
        _ = try #require(kept.draw(compile(first), areas: nil))
        let partly = compile(second, change: SceneChange.between(first, second) { _ in 0 })
        let areas = try #require(partly.areas)
        #expect(!areas.isEmpty)
        #expect(areas.reduce(0) { $0 + Int($1.width * $1.height) } < 96 * 64 / 2, "only a part is drawn again")
        let drawnPartly = try #require(kept.draw(partly, areas: areas))

        let fresh = try #require(Picture(renderer, width: 96, height: 64))
        #expect(drawnPartly == fresh.draw(compile(second), areas: nil))
    }

    @Test func aFrameOfManyShapesAndLinesDrawnOnlyWhereItChangedShowsWhatAFrameDrawnWholeShows() throws {
        // Hairlines first, so the triangles after them start at an odd vertex of the list the pass is set to once.
        func line(_ x: Float) -> DrawCommand {
            .shape(ShapeCommand(geometry: .hairline(points: [RenderPoint(x: x, y: 2), RenderPoint(x: 95 - x, y: 62), RenderPoint(x: x + 9, y: 40)],
                                                    closed: false), color: RenderColor(0.9, 0.9, 0.2, 1)))
        }
        var cells: [DrawCommand] = [line(3), line(30)]
        for row in 0..<6 { for column in 0..<9 {
            cells.append(box(Float(column) * 10 + 2, Float(row) * 10 + 3, 8, 7, RenderColor(Float(column) / 9, Float(row) / 6, 0.5, 1), corner: 2))
        } }
        let first = scene(cells + [box(20, 20, 9, 9, RenderColor(1, 1, 1, 0.6), corner: 3)])
        let second = scene(cells + [box(62, 34, 9, 9, RenderColor(1, 1, 1, 0.6), corner: 3)])

        let renderer = try #require(WGPURenderer(headless: ()))
        let kept = try #require(Picture(renderer, width: 96, height: 64))
        _ = try #require(kept.draw(compile(first), areas: nil))
        let partly = compile(second, change: SceneChange.between(first, second) { _ in 0 })
        let areas = try #require(partly.areas)
        #expect(!areas.isEmpty)
        let drawnPartly = try #require(kept.draw(partly, areas: areas))
        let fresh = try #require(Picture(renderer, width: 96, height: 64))
        #expect(drawnPartly == fresh.draw(compile(second), areas: nil))
    }

    @Test func aFrameWithABackgroundThatLetsThroughIsDrawnWholeWhateverPlacesItIsGiven() throws {
        let first = scene([box(10, 10, 30, 30, RenderColor(0.9, 0.3, 0.2, 1))])
        let second = scene([box(50, 10, 30, 30, RenderColor(0.2, 0.9, 0.3, 1))], background: 0.5)
        let renderer = try #require(WGPURenderer(headless: ()))
        let given = try #require(Picture(renderer, width: 96, height: 64)), whole = try #require(Picture(renderer, width: 96, height: 64))
        _ = try #require(given.draw(compile(first), areas: nil))
        #expect(given.draw(compile(second), areas: [PixelRect(x: 0, y: 0, width: 4, height: 4)]) == whole.draw(compile(second), areas: nil))
    }
}
