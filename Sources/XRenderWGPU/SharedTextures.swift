import Foundation
import WGPUKit
import XRender

/// A texture on a `WGPUSharedContext`'s device that a worker renders into and the window's renderer then draws as a sprite.
public final class WGPUSharedTexture: XExternalTexture, @unchecked Sendable {
    public let width: Int
    public let height: Int
    public let format: WGPUTextureFormat
    public let context: WGPUSharedContext
    public let texture: WGPUTexture
    public let view: WGPUTextureView

    /// A render target that can also be sampled. `format` is what the worker's pass writes (RGBA8 for a finished picture).
    public init?(context: WGPUSharedContext, width: Int, height: Int, format: WGPUTextureFormat = WGPUTextureFormat_RGBA8Unorm) {
        guard width > 0, height > 0 else { return nil }
        var descriptor = WGPUTextureDescriptor()
        descriptor.usage = WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopySrc
        descriptor.dimension = WGPUTextureDimension_2D
        descriptor.size = WGPUExtent3D(width: UInt32(width), height: UInt32(height), depthOrArrayLayers: 1)
        descriptor.format = format
        descriptor.mipLevelCount = 1
        descriptor.sampleCount = 1
        guard let texture = wgpuDeviceCreateTexture(context.device, &descriptor) else { return nil }
        guard let view = wgpuTextureCreateView(texture, nil) else { wgpuTextureRelease(texture); return nil }
        self.context = context
        self.texture = texture
        self.view = view
        self.width = width
        self.height = height
        self.format = format
    }

    /// Takes `texture`, made on `context`'s device, as its own: it is released with this.
    init?(context: WGPUSharedContext, adopting texture: WGPUTexture, width: Int, height: Int, format: WGPUTextureFormat) {
        guard let view = wgpuTextureCreateView(texture, nil) else { wgpuTextureRelease(texture); return nil }
        self.context = context
        self.texture = texture
        self.view = view
        self.width = width
        self.height = height
        self.format = format
    }

    deinit {
        wgpuTextureViewRelease(view)
        wgpuTextureRelease(texture)
    }
}

extension WGPURenderer {
    /// This renderer's device and queue, for a worker that renders pictures for it.
    public var sharedContext: WGPUSharedContext { sharedContextStorage }

    public func adoptExternalTexture(_ id: TextureID, _ external: any XExternalTexture) {
        guard let shared = external as? WGPUSharedTexture, shared.context.device == device else { return }
        adoptShared(id, shared)
    }
}

#if canImport(Metal)
import Metal

extension WGPUSharedTexture {
    /// One picture's memory on two devices of one GPU, nothing copied: drawn into on `drawnOn`, drawn by a renderer on
    /// `shownOn`. Each device has a queue of its own, so what one submits does not wait behind the other's; nor is it put in
    /// order with it. Nil when the two are not on one Metal device.
    public static func pair(drawnOn: WGPUSharedContext, shownOn: WGPUSharedContext, width: Int, height: Int,
                            format: WGPUTextureFormat = WGPUTextureFormat_RGBA8Unorm) -> (drawn: WGPUSharedTexture, shown: WGPUSharedTexture)? {
        guard width > 0, height > 0, let device = drawnOn.metalDevice, shownOn.metalDevice === device,
              let pixelFormat = [MTLPixelFormat.rgba8Unorm, .bgra8Unorm, .rgba16Float, .rgba16Unorm, .rgba32Float]
                .first(where: { wgpuTextureFormat(for: $0) == format }) else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: pixelFormat, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        guard let metal = device.makeTexture(descriptor: descriptor),
              let drawn = try? drawnOn.importMetalTexture(metal, usage: WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopySrc),
              let drawnTexture = WGPUSharedTexture(context: drawnOn, adopting: drawn, width: width, height: height, format: format),
              let shown = try? shownOn.importMetalTexture(metal, usage: WGPUTextureUsage_TextureBinding),
              let shownTexture = WGPUSharedTexture(context: shownOn, adopting: shown, width: width, height: height, format: format) else { return nil }
        return (drawnTexture, shownTexture)
    }
}
#endif
