import Foundation
import CWGPU
import XRender

/// The GPU a renderer draws with, for others to draw on too (a worker thread that renders a preview). wgpu's device and queue
/// are thread-safe, and everything submitted to one queue runs in the order it was submitted, so a worker that submits a picture
/// and only then names its texture to the UI thread can be sure that the frame which draws it sees the finished picture. Nothing
/// waits and nothing is copied through the CPU.
public final class WGPUSharedContext: @unchecked Sendable {
    package let device: WGPUDevice
    package let queue: WGPUQueue

    init(device: WGPUDevice, queue: WGPUQueue) {
        wgpuDeviceAddRef(device)
        wgpuQueueAddRef(queue)
        self.device = device
        self.queue = queue
    }

    deinit {
        wgpuQueueRelease(queue)
        wgpuDeviceRelease(device)
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var window: WGPUSharedContext?

    /// The context of the window's renderer (the first one with a surface), or nil before it exists.
    public static var current: WGPUSharedContext? { lock.withLock { window } }

    static func publish(_ context: WGPUSharedContext) {
        lock.withLock { if window == nil { window = context } }
    }

    static func retire(_ context: WGPUSharedContext) {
        lock.withLock { if window === context { window = nil } }
    }
}

/// A texture on a `WGPUSharedContext`'s device that a worker renders into and the window's renderer then draws as a sprite.
public final class WGPUSharedTexture: XExternalTexture, @unchecked Sendable {
    public let width: Int
    public let height: Int
    public let format: WGPUTextureFormat
    package let context: WGPUSharedContext
    package let texture: WGPUTexture
    package let view: WGPUTextureView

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
