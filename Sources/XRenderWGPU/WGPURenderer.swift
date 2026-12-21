import WGPUKit
import CWGPU
import XRender
import XShader

private let laserPreviewShaderSource = """
struct LaserPoint {
    position: vec4<f32>,
    color: vec4<f32>,
};
@group(0) @binding(0) var<storage, read> points: array<LaserPoint>;
@group(0) @binding(1) var<storage, read> modes: array<u32>;
struct LaserOut {
    @builtin(position) position: vec4<f32>,
    @location(0) color: vec4<f32>,
    @location(1) @interpolate(flat) viewBounds: vec4<f32>,
};
fn litAt(i: u32) -> bool {
    let c = points[i].color;
    return modes[i] != 2u && c.a > 0.0 && max(max(c.r, c.g), c.b) > 0.0;
}
struct Rest {
    lone: bool,
    first: u32,
    last: u32,
    lit: u32,
};
// The run of vertices of a shape (first...last) that sit on the position of vertex i, and whether it stands alone: some vertex
// of it is lit, and no lit line runs into it or out of it (a line is a pair of lit vertices at two positions).
fn restAround(i: u32, shapeFirst: u32, shapeLast: u32) -> Rest {
    let p = points[i].position;
    var r: Rest;
    r.lone = false;
    var s = i;
    var steps = 0u;
    loop {
        if (s == shapeFirst || any(points[s - 1u].position != p)) { break; }
        steps = steps + 1u;
        if (steps > 512u) { return r; }
        s = s - 1u;
    }
    var e = i;
    loop {
        if (e == shapeLast || any(points[e + 1u].position != p)) { break; }
        steps = steps + 1u;
        if (steps > 1024u) { return r; }
        e = e + 1u;
    }
    r.first = s;
    r.last = e;
    var found = false;
    for (var k = s; k <= e; k = k + 1u) {
        if (litAt(k)) { r.lit = k; found = true; break; }
    }
    let lineIn = s > shapeFirst && litAt(s - 1u) && litAt(s);
    let lineOut = e < shapeLast && litAt(e) && litAt(e + 1u);
    r.lone = found && e > s && !lineIn && !lineOut;
    return r;
}
@vertex
fn vs_main(
    @builtin(vertex_index) index: u32,
    @location(0) c0: vec4<f32>, @location(1) c1: vec4<f32>,
    @location(2) c2: vec4<f32>, @location(3) c3: vec4<f32>,
    @location(4) viewport: vec4<f32>, @location(5) viewBounds: vec4<f32>,
    @location(6) shapeRange: vec2<u32>,
    @location(7) look: vec4<f32>
) -> LaserOut {
    // A point is drawn as a small cross, so it shows where a line would draw nothing: a shape of one vertex, or a run of vertices
    // resting on one position (a held dot, a star the zone's dwell setting holds) with no lit line running into it or out of it.
    // A rest inside a line is not a point: a paced line holds each of its vertices once, and a cross on each drew the line as a
    // white string of beads. The cross of a run is drawn once, by two pairs: the pair that starts the run draws it across, and
    // the pair that starts at the run's last vertex draws it up (a line out of a lone run is not drawn, so that pair is free; a
    // shape has a last pair of its own, both ends on the last vertex, for a run that ends the shape).
    let count = shapeRange.y;
    let shapeFirst = shapeRange.x;
    let shapeLast = shapeFirst + count - 1u;
    let single = count == 1u;
    let pair = index / 2u;
    let tail = !single && pair == count - 1u;
    let aIndex = shapeFirst + select(pair, 0u, single);
    let bIndex = select(aIndex + 1u, aIndex, single || tail);
    let a = points[aIndex];
    let b = points[bIndex];
    var out: LaserOut;
    out.viewBounds = viewBounds;
    var shown = false;
    var cross = 0u;  // 0 a line, 1 the stroke across, 2 the stroke up
    var position = a.position;
    var color = a.color;
    let restsOnBefore = aIndex > shapeFirst && all(points[aIndex - 1u].position == a.position);
    if (single) {
        shown = litAt(aIndex);
        cross = select(2u, 1u, index < 2u);
    } else if (!tail && any(a.position != b.position)) {
        shown = litAt(aIndex) && litAt(bIndex);
        if (shown) {
            if ((index % 2u) == 1u) { position = b.position; color = b.color; }
        } else if (restsOnBefore) {
            let rest = restAround(aIndex, shapeFirst, shapeLast);
            if (rest.lone) { shown = true; cross = 2u; color = points[rest.lit].color; }
        }
    } else if ((!tail && !restsOnBefore) || (tail && restsOnBefore)) {
        let rest = restAround(aIndex, shapeFirst, shapeLast);
        if (rest.lone) { shown = true; cross = select(2u, 1u, !tail); color = points[rest.lit].color; }
    }
    if (!shown) {
        out.position = vec4<f32>(2.0, 2.0, 0.0, 1.0);
        out.color = vec4<f32>(0.0);
        return out;
    }
    let clip = mat4x4<f32>(c0, c1, c2, c3) * position;
    out.position = vec4<f32>(
        clip.x * viewport.z + clip.w * (2.0 * viewport.x + viewport.z - 1.0),
        clip.y * viewport.w + clip.w * (1.0 - 2.0 * viewport.y - viewport.w),
        (clip.z + clip.w) * 0.5, clip.w);
    // look.x is the display gamma: a dim drive level is drawn brighter, the way a laser's dim light looks
    let drive = clamp(color.rgb * color.a, vec3<f32>(0.0), vec3<f32>(1.0));
    out.color = vec4<f32>(pow(drive, vec3<f32>(1.0 / max(look.x, 0.05))), color.a);
    if (cross != 0u) {
        // two pixels to each side, in clip units (the target is viewBounds.z / viewport.z pixels wide)
        let step = vec2<f32>(2.0 * viewport.z / viewBounds.z, 2.0 * viewport.w / viewBounds.w) * 2.0 * out.position.w;
        let sign = select(-1.0, 1.0, (index % 2u) == 1u);
        if (cross == 1u) { out.position.x = out.position.x + sign * step.x; }
        else { out.position.y = out.position.y + sign * step.y; }
    }
    return out;
}
@fragment
fn fs_main(in: LaserOut) -> @location(0) vec4<f32> {
    if (in.position.x < in.viewBounds.x || in.position.y < in.viewBounds.y
        || in.position.x >= in.viewBounds.x + in.viewBounds.z
        || in.position.y >= in.viewBounds.y + in.viewBounds.w) { discard; }
    return in.color;
}
"""

/// Cross-platform WebGPU renderer. Platform code supplies only the surface.
/// Everything submitted here is backend-neutral geometry compiled from a `Scene`.
public final class WGPURenderer: XTextureRenderer {
    private final class PipelineScopeResult { var done = false; var message = "" }
    private static let maxShaderRegions = 16
    // resolution/time/intensity/effectCount/composition, the three depth-linearising
    // constants, and padding up to a 16-byte boundary (12 floats), then 16 Effect
    // structs (rect, three param vec4s, kind + trailing padding: 20 floats each).
    private static let postHeaderFloatCount = 12
    private static let effectFloatCount = 20
    private static let postUniformFloatCount = postHeaderFloatCount + maxShaderRegions * effectFloatCount
    let instance: WGPUInstance
    /// nil for a headless renderer (`init(headless:)`), which only draws to
    /// offscreen textures via `renderToImage`.
    private let surface: WGPUSurface?
    private let adapter: WGPUAdapter
    let device: WGPUDevice
    let queue: WGPUQueue
    let sharedContextStorage: WGPUSharedContext
    private let shader: WGPUShaderModule
    private let pipeline: WGPURenderPipeline
    private var linePipeline: WGPURenderPipeline?
    private var laserPreviewShader: WGPUShaderModule?
    private var laserPreviewPipeline: WGPURenderPipeline?
    private var laserPreviewPipelineLayout: WGPUPipelineLayout?
    private var laserPreviewBindGroupLayout: WGPUBindGroupLayout?
    private struct LaserPreviewGPURecord {
        var vertices: WGPUBuffer
        var vertexCapacity: Int
        var modes: WGPUBuffer
        var modeCapacity: Int
        var instance: WGPUBuffer
        var instanceCapacity: Int
        var ranges: WGPUBuffer
        var rangeCapacity: Int
        var bindGroup: WGPUBindGroup
        /// What each buffer holds now. A frame whose preview is the same as the last one (a paused cell, the part of
        /// the window that did not change) writes nothing: every `wgpuQueueWriteBuffer` allocates a staging buffer.
        var heldVertices: [Float] = []
        var heldModes: [UInt32] = []
        var heldInstances: [Float] = []
        var heldRanges: [UInt32] = []
    }
    private var laserPreviewRecords: [LaserPreviewGPURecord] = []

    let surfaceFormat = WGPUTextureFormat_BGRA8Unorm
    var configuredWidth: UInt32 = 0
    var configuredHeight: UInt32 = 0
    /// Size every offscreen target (scene, shader layers, X3D planes) is created at.
    var configuredSize: PassSize { PassSize(width: configuredWidth, height: configuredHeight) }
    private var vertexBuffer: WGPUBuffer?
    private var vertexBufferCapacity = 0
    /// What the root frame's geometry buffers hold, so a frame that compiles to the same vertices uploads nothing.
    private var heldShapeVertices: [Float] = []
    private var heldSpriteVertices: [Float] = []
    private var heldFontVertices: [Float] = []

    // Sprite path. Created lazily on the first `registerTexture` so a shape-only
    // frame renders byte-for-byte as it did before this pipeline existed.
    private var spriteShader: WGPUShaderModule?
    private var spritePipeline: WGPURenderPipeline?
    private var spriteBindGroupLayout: WGPUBindGroupLayout?
    private var spriteSampler: WGPUSampler?
    private var spriteVertexBuffer: WGPUBuffer?
    private var spriteVertexBufferCapacity = 0
    // SDF font vertices have their own compact pipeline, so texture sprites
    // do not pay for outline attributes they cannot use.
    private var fontShader: WGPUShaderModule?
    private var fontPipeline: WGPURenderPipeline?
    private var fontVertexBuffer: WGPUBuffer?
    private var fontVertexBufferCapacity = 0

    private struct TextureRecord {
        var texture: WGPUTexture
        var view: WGPUTextureView
        var bindGroup: WGPUBindGroup
        /// Set for a texture a worker drew: it, and its view, belong to that object, which this keeps alive.
        var external: WGPUSharedTexture?

        func release() {
            wgpuBindGroupRelease(bindGroup)
            if external == nil {
                wgpuTextureViewRelease(view)
                wgpuTextureRelease(texture)
            }
        }
    }
    private var textures: [UInt32: TextureRecord] = [:]

    /// Fullscreen post pass (dither + VHS). 0 disables it; the scene renders
    /// straight to the surface.
    public var postIntensity: Float = 0.0
    private var postShader: WGPUShaderModule?
    private var postPipeline: WGPURenderPipeline?
    private var postBindGroupLayout: WGPUBindGroupLayout?
    private var postSampler: WGPUSampler?
    private var postUniformBuffer: WGPUBuffer?
    private var sceneTexture: WGPUTexture?
    private var sceneView: WGPUTextureView?
    private var postBindGroup: WGPUBindGroup?
    private var sceneTextureWidth: UInt32 = 0
    private var sceneTextureHeight: UInt32 = 0
    /// Six corners covering the target in a frame's background, laid down before a place is drawn again; and the colour
    /// they were last written in.
    private var backdropBuffer: WGPUBuffer?
    private var backdropColor: RenderColor?

    struct LayerTarget {
        var texture: WGPUTexture
        var view: WGPUTextureView
    }
    struct GeometryBuffers {
        var shapes: WGPUBuffer?
        var sprites: WGPUBuffer?
        var fonts: WGPUBuffer?
    }
    /// One transparent render target per nesting depth. Reusing them across
    /// frames avoids allocation churn while still allowing nested view layers.
    private var shaderLayerTargets: [LayerTarget] = []
    /// Layer composites need independent uniforms/bind groups because several
    /// passes can be encoded before the command buffer is submitted.
    var transientPostBindGroups: [WGPUBindGroup] = []
    var transientPostUniformBuffers: [WGPUBuffer] = []
    /// Layer geometry cannot reuse the root frame's buffers: all passes run
    /// after command-buffer submission, so a later CPU upload would otherwise
    /// overwrite vertices referenced by an earlier encoded pass.
    private var transientGeometryBuffers: [WGPUBuffer] = []

    var x3dShaderSources: [ShaderKey: String] = [:]
    var x3dModules: [ShaderKey: WGPUShaderModule] = [:]
    var x3dPipelines: [String: WGPURenderPipeline] = [:]
    var x3dComputePipelines: [String: WGPUComputePipeline] = [:]
    var x3dGroupLayouts: [String: WGPUBindGroupLayout] = [:]
    var x3dPipelineLayouts: [String: WGPUPipelineLayout] = [:]
    var x3dResources: [X3DResourceID: X3DResourceRecord] = [:]
    var x3dSampler: WGPUSampler?
    var x3dFailures: Set<String> = []
    var x3dDepthTargets: [String: (texture: WGPUTexture, view: WGPUTextureView)] = [:]
    /// What each plane target was last drawn with, so a plane whose frame has not changed is not drawn again.
    var x3dPlaneContents: [CompiledFrame?] = []
    var x3dPlaneTargets: [(texture: WGPUTexture, view: WGPUTextureView, width: UInt32, height: UInt32)] = []
    /// The depth of the X3D pass that last drew with depth in the scene being post-processed, with what is needed to turn it back
    /// into a distance from its camera: `distance = a / (b - depth)`, and the distance to the camera's target.
    var x3dDepthInfo: (view: WGPUTextureView, a: Float, b: Float, focus: Float)?
    /// A 1×1 stand-in bound when no pass drew depth; the shader recognises it by its size.
    var postDummyDepthTexture: WGPUTexture?
    var postDummyDepthView: WGPUTextureView?
    var x3dFrameIndex: UInt32 = 0
    var x3dLastTime: Float?
    var x3dTime: Float = 0
    var x3dDeltaTime: Float = 0

    /// The closure is the sole vendor seam. It receives the WebGPU instance
    /// and creates a surface from the vendor window/layer handle.
    public convenience init?(makeSurface: (WGPUInstance) -> WGPUSurface?) {
        guard let instance = wgpuCreateInstance(nil) else { return nil }
        guard let surface = makeSurface(instance) else {
            wgpuInstanceRelease(instance)
            return nil
        }
        self.init(ownedInstance: instance, surface: surface)
    }

    /// C-ABI friendly ownership handoff used by thin vendor shells.
    public convenience init?(
        ownedInstancePointer: UnsafeMutableRawPointer,
        surfacePointer: UnsafeMutableRawPointer
    ) {
        self.init(
            ownedInstance: OpaquePointer(ownedInstancePointer),
            surface: OpaquePointer(surfacePointer)
        )
    }

    /// A renderer with no window: it draws `CompiledFrame`s into offscreen
    /// textures and reads them back (`renderToImage`). Same pipelines, same
    /// WGSL as the on-screen renderer, so previews match what ships.
    public convenience init?(headless: Void) {
        guard let instance = wgpuCreateInstance(nil) else { return nil }
        self.init(ownedInstance: instance, surface: nil)
    }

    private init?(ownedInstance instance: WGPUInstance, surface: WGPUSurface?) {
        installWGPULoggingOnce()
        func releaseSurface() { if let surface { wgpuSurfaceRelease(surface) } }
        guard let adapter = requestAdapterSync(instance: instance, surface: surface) else {
            releaseSurface(); wgpuInstanceRelease(instance); return nil
        }
        guard let device = requestDeviceSync(instance: instance, adapter: adapter) else {
            wgpuAdapterRelease(adapter); releaseSurface(); wgpuInstanceRelease(instance); return nil
        }
        guard let queue = wgpuDeviceGetQueue(device) else {
            wgpuDeviceRelease(device); wgpuAdapterRelease(adapter)
            releaseSurface(); wgpuInstanceRelease(instance); return nil
        }
        guard let shader = Self.makeShaderModule(device: device, wgsl: drawListWGSL),
              let pipeline = Self.makePipeline(device: device, shader: shader, format: surfaceFormat) else {
            wgpuQueueRelease(queue); wgpuDeviceRelease(device); wgpuAdapterRelease(adapter)
            releaseSurface(); wgpuInstanceRelease(instance); return nil
        }

        self.instance = instance
        self.surface = surface
        self.adapter = adapter
        self.device = device
        self.queue = queue
        self.shader = shader
        self.pipeline = pipeline
        self.sharedContextStorage = WGPUSharedContext(device: device, queue: queue)
        if surface != nil { WGPUSharedContext.publish(sharedContextStorage) }
    }

    deinit {
        for record in textures.values { record.release() }
        WGPUSharedContext.retire(sharedContextStorage)
        if let spriteVertexBuffer { wgpuBufferRelease(spriteVertexBuffer) }
        if let fontVertexBuffer { wgpuBufferRelease(fontVertexBuffer) }
        for record in laserPreviewRecords {
            wgpuBufferRelease(record.vertices)
            wgpuBufferRelease(record.modes)
            wgpuBufferRelease(record.instance)
            wgpuBufferRelease(record.ranges)
            wgpuBindGroupRelease(record.bindGroup)
        }
        if let laserPreviewPipeline { wgpuRenderPipelineRelease(laserPreviewPipeline) }
        if let laserPreviewPipelineLayout { wgpuPipelineLayoutRelease(laserPreviewPipelineLayout) }
        if let laserPreviewBindGroupLayout { wgpuBindGroupLayoutRelease(laserPreviewBindGroupLayout) }
        if let laserPreviewShader { wgpuShaderModuleRelease(laserPreviewShader) }
        if let fontPipeline { wgpuRenderPipelineRelease(fontPipeline) }
        if let fontShader { wgpuShaderModuleRelease(fontShader) }
        if let spritePipeline { wgpuRenderPipelineRelease(spritePipeline) }
        if let spriteBindGroupLayout { wgpuBindGroupLayoutRelease(spriteBindGroupLayout) }
        if let spriteSampler { wgpuSamplerRelease(spriteSampler) }
        if let spriteShader { wgpuShaderModuleRelease(spriteShader) }
        if let postBindGroup { wgpuBindGroupRelease(postBindGroup) }
        if let sceneView { wgpuTextureViewRelease(sceneView) }
        if let sceneTexture { wgpuTextureRelease(sceneTexture) }
        if let backdropBuffer { wgpuBufferRelease(backdropBuffer) }
        if let postUniformBuffer { wgpuBufferRelease(postUniformBuffer) }
        if let postPipeline { wgpuRenderPipelineRelease(postPipeline) }
        if let postBindGroupLayout { wgpuBindGroupLayoutRelease(postBindGroupLayout) }
        if let postSampler { wgpuSamplerRelease(postSampler) }
        if let postShader { wgpuShaderModuleRelease(postShader) }
        if let postDummyDepthView { wgpuTextureViewRelease(postDummyDepthView) }
        if let postDummyDepthTexture { wgpuTextureRelease(postDummyDepthTexture) }
        releaseShaderLayerTargets()
        releaseTransientPostResources()
        releaseTransientGeometryBuffers()
        releaseX3DResources()
        if let vertexBuffer { wgpuBufferRelease(vertexBuffer) }
        wgpuRenderPipelineRelease(pipeline)
        if let linePipeline { wgpuRenderPipelineRelease(linePipeline) }
        wgpuShaderModuleRelease(shader)
        wgpuQueueRelease(queue)
        wgpuDeviceRelease(device)
        wgpuAdapterRelease(adapter)
        if let surface { wgpuSurfaceRelease(surface) }
        wgpuInstanceRelease(instance)
    }

    public func configure(width: UInt32, height: UInt32) {
        guard width > 0, height > 0 else { return }
        guard width != configuredWidth || height != configuredHeight else { return }
        guard let surface else {
            configuredWidth = width
            configuredHeight = height
            releaseShaderLayerTargets()
            return
        }

        var config = WGPUSurfaceConfiguration()
        config.device = device
        config.format = surfaceFormat
        config.usage = WGPUTextureUsage_RenderAttachment
        config.width = width
        config.height = height
        config.alphaMode = WGPUCompositeAlphaMode_Opaque
        config.presentMode = WGPUPresentMode_Fifo
        wgpuSurfaceConfigure(surface, &config)
        configuredWidth = width
        configuredHeight = height
        releaseShaderLayerTargets()
    }

    /// Acquire the current surface drawable, hand its view + a fresh encoder to
    /// `encode`, submit, and **always present**. Once `wgpuSurfaceGetCurrentTexture`
    /// hands back a drawable it MUST be presented — a dropped drawable wedges the
    /// next `wgpuSurfaceGetCurrentTexture` in a wait that survives SIGKILL on
    /// macOS. So even a failed encode (`wgpuCommandEncoderFinish` → nil from a
    /// validation error) still presents, showing one bad frame instead of hanging.
    private func withDrawable(_ encode: (WGPUTextureView, WGPUCommandEncoder, PassSize) -> Void) {
        guard let surface, configuredWidth > 0, configuredHeight > 0 else { return }

        var surfaceTexture = WGPUSurfaceTexture()
        wgpuSurfaceGetCurrentTexture(surface, &surfaceTexture)
        switch surfaceTexture.status {
        case WGPUSurfaceGetCurrentTextureStatus_SuccessOptimal,
             WGPUSurfaceGetCurrentTextureStatus_SuccessSuboptimal:
            break
        case WGPUSurfaceGetCurrentTextureStatus_Timeout,
             WGPUSurfaceGetCurrentTextureStatus_Outdated:
            if let texture = surfaceTexture.texture { wgpuTextureRelease(texture) }
            return
        default:
            if let texture = surfaceTexture.texture { wgpuTextureRelease(texture) }
            let width = configuredWidth, height = configuredHeight
            configuredWidth = 0; configuredHeight = 0
            configure(width: width, height: height)
            return
        }
        guard let texture = surfaceTexture.texture else { return }

        var didPresent = false
        func present() {
            guard !didPresent else { return }
            didPresent = true
            _ = wgpuSurfacePresent(surface)
            _ = wgpuDevicePoll(device, 0, nil)
        }
        defer {
            present()
            wgpuTextureRelease(texture)
        }

        // The drawable can differ from the configured size for a frame while a resize
        // settles, so its own size is what passes drawing straight into it clamp to.
        let drawableSize = PassSize(width: wgpuTextureGetWidth(texture), height: wgpuTextureGetHeight(texture))

        guard let view = wgpuTextureCreateView(texture, nil) else { return }
        defer { wgpuTextureViewRelease(view) }
        guard let encoder = wgpuDeviceCreateCommandEncoder(device, nil) else { return }
        defer { wgpuCommandEncoderRelease(encoder) }

        encode(view, encoder, drawableSize)

        if let commandBuffer = wgpuCommandEncoderFinish(encoder, nil) {
            // The imported C signature is `UnsafePointer<WGPUCommandBuffer?>?`:
            // pass an optional command-buffer slot, not a pointer to the
            // non-optional OpaquePointer returned by `Finish`.
            var submitted: WGPUCommandBuffer? = commandBuffer
            withUnsafePointer(to: &submitted) {
                wgpuQueueSubmit(queue, 1, $0)
            }
            wgpuCommandBufferRelease(commandBuffer)
        } else if !loggedFinishFailure {
            loggedFinishFailure = true
            rendererLog("[WGPU] command encoder finish failed — presenting an unrendered drawable")
        }
        present()
    }
    private var loggedFinishFailure = false

    // MARK: - Scene path (DrawCommand)

    /// The full mip chain of a premultiplied RGBA8 image: level 0 is the image, each
    /// next level a 2×2 box average (edges clamp for odd sizes), down to 1×1.
    ///
    /// Runs for every texture at launch, so it is written with raw buffers and
    /// while-loops and pinned to `-O`: the generic `Range` iteration a plain
    /// `for` compiles to under Debug made startup take minutes.
    @_optimize(speed)
    public static func mipChain(rgba: [UInt8], width: Int, height: Int) -> [(rgba: [UInt8], width: Int, height: Int)] {
        var levels = [(rgba: rgba, width: width, height: height)]
        var srcW = width, srcH = height
        var src = rgba
        while srcW > 1 || srcH > 1 {
            let w = max(1, srcW / 2), h = max(1, srcH / 2)
            let lastW = srcW, lastH = srcH
            var next = [UInt8](repeating: 0, count: w * h * 4)
            src.withUnsafeBufferPointer { s in
                next.withUnsafeMutableBufferPointer { d in
                    boxDownsample(s.baseAddress!, srcWidth: lastW, srcHeight: lastH, into: d.baseAddress!, width: w, height: h)
                }
            }
            levels.append((next, w, h))
            src = next
            srcW = w; srcH = h
        }
        return levels
    }

    /// One 2×2 box-filter step. It lives in its own function, not in the
    /// closures of `mipChain`: `@_optimize(speed)` does not reach a closure's
    /// body, so a loop written inside one still runs unoptimised in Debug.
    @_optimize(speed)
    private static func boxDownsample(
        _ s: UnsafePointer<UInt8>, srcWidth lastW: Int, srcHeight lastH: Int,
        into d: UnsafeMutablePointer<UInt8>, width w: Int, height h: Int
    ) {
        var y = 0
        while y < h {
            let y0 = min(2 * y, lastH - 1), y1 = min(2 * y + 1, lastH - 1)
            var x = 0
            while x < w {
                let x0 = min(2 * x, lastW - 1), x1 = min(2 * x + 1, lastW - 1)
                let a = (y0 * lastW + x0) * 4, b = (y0 * lastW + x1) * 4
                let c = (y1 * lastW + x0) * 4, e = (y1 * lastW + x1) * 4
                let o = (y * w + x) * 4
                var ch = 0
                while ch < 4 {
                    let sum = Int(s[a + ch]) + Int(s[b + ch]) + Int(s[c + ch]) + Int(s[e + ch])
                    d[o + ch] = UInt8((sum + 2) / 4)
                    ch += 1
                }
                x += 1
            }
            y += 1
        }
    }

    /// Upload an RGBA8 image (premultiplied alpha, tightly packed, top row
    /// first) under `id`. Replaces any existing texture with that id.
    ///
    /// With `mipmaps` the whole chain down to 1×1 is built (2×2 box filter, on the
    /// premultiplied values) and uploaded, so art authored large and drawn small
    /// doesn't shimmer. Leave it off for a texture that `updateTexture` rewrites
    /// (the glyph atlas): only the base level would change.
    public func registerTexture(_ id: TextureID, rgba: [UInt8], width: Int, height: Int) {
        registerTexture(id, rgba: rgba, width: width, height: height, mipmaps: false)
    }

    public func registerTexture(_ id: TextureID, rgba: [UInt8], width: Int, height: Int, mipmaps: Bool) {
        guard width > 0, height > 0, rgba.count >= width * height * 4 else { return }
        let levels = mipmaps ? Self.mipChain(rgba: rgba, width: width, height: height) : [(rgba: rgba, width: width, height: height)]
        registerTexture(id, levels: levels)
    }

    /// Upload an image whose mip chain was already built (`mipChain`), level 0
    /// first. Building the chain is pure CPU work, so a loader can do it on
    /// several threads and hand the results to this (main-thread) call.
    public func registerTexture(_ id: TextureID, levels: [(rgba: [UInt8], width: Int, height: Int)]) {
        guard let base = levels.first, base.width > 0, base.height > 0,
              base.rgba.count >= base.width * base.height * 4 else { return }
        let width = base.width, height = base.height
        guard ensureSpriteResources() else { return }

        var descriptor = WGPUTextureDescriptor()
        descriptor.usage = WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst
        descriptor.dimension = WGPUTextureDimension_2D
        descriptor.size = WGPUExtent3D(width: UInt32(width), height: UInt32(height), depthOrArrayLayers: 1)
        descriptor.format = WGPUTextureFormat_RGBA8Unorm
        descriptor.mipLevelCount = UInt32(levels.count)
        descriptor.sampleCount = 1
        guard let texture = wgpuDeviceCreateTexture(device, &descriptor),
              let view = wgpuTextureCreateView(texture, nil) else {
            return
        }

        for (level, image) in levels.enumerated() {
            var destination = WGPUTexelCopyTextureInfo()
            destination.texture = texture
            destination.mipLevel = UInt32(level)
            destination.aspect = WGPUTextureAspect_All
            var layout = WGPUTexelCopyBufferLayout()
            layout.bytesPerRow = UInt32(image.width * 4)
            layout.rowsPerImage = UInt32(image.height)
            var extent = WGPUExtent3D(width: UInt32(image.width), height: UInt32(image.height), depthOrArrayLayers: 1)
            image.rgba.withUnsafeBytes { bytes in
                wgpuQueueWriteTexture(queue, &destination, bytes.baseAddress, bytes.count, &layout, &extent)
            }
        }

        var entries = [WGPUBindGroupEntry(), WGPUBindGroupEntry()]
        entries[0].binding = 0
        entries[0].textureView = view
        entries[1].binding = 1
        entries[1].sampler = spriteSampler
        let bindGroup = entries.withUnsafeBufferPointer { pointer -> WGPUBindGroup? in
            var descriptor = WGPUBindGroupDescriptor()
            descriptor.layout = spriteBindGroupLayout
            descriptor.entryCount = pointer.count
            descriptor.entries = pointer.baseAddress
            return wgpuDeviceCreateBindGroup(device, &descriptor)
        }
        guard let bindGroup else {
            wgpuTextureViewRelease(view); wgpuTextureRelease(texture); return
        }

        textures[id.rawValue]?.release()
        textures[id.rawValue] = TextureRecord(texture: texture, view: view, bindGroup: bindGroup)

        // `wgpuQueueWriteTexture` only stages the bytes; they stay resident until
        // the next submit. At launch hundreds of textures register before any
        // frame is submitted, so flush per texture or the staging copies of the
        // whole art set (~1 GB) pile up.
        wgpuQueueSubmit(queue, 0, nil)
        _ = wgpuDevicePoll(device, 0, nil)
    }

    /// Overwrite a horizontal band of an existing texture (dynamic glyph
    /// atlas). `y` and `height` are rows from the top; the band spans the full
    /// texture width so `bytesPerRow` stays copy-aligned.
    public func updateTexture(_ id: TextureID, rgba: [UInt8], y: Int, width: Int, height: Int) {
        guard height > 0, width > 0, rgba.count >= width * height * 4,
              let record = textures[id.rawValue] else { return }
        var destination = WGPUTexelCopyTextureInfo()
        destination.texture = record.texture
        destination.aspect = WGPUTextureAspect_All
        destination.origin = WGPUOrigin3D(x: 0, y: UInt32(max(0, y)), z: 0)
        var layout = WGPUTexelCopyBufferLayout()
        layout.bytesPerRow = UInt32(width * 4)
        layout.rowsPerImage = UInt32(height)
        var extent = WGPUExtent3D(width: UInt32(width), height: UInt32(height), depthOrArrayLayers: 1)
        rgba.withUnsafeBytes { bytes in
            wgpuQueueWriteTexture(queue, &destination, bytes.baseAddress, bytes.count, &layout, &extent)
        }
    }

    public func removeTexture(_ id: TextureID) {
        guard let record = textures.removeValue(forKey: id.rawValue) else { return }
        record.release()
    }

    /// Names a worker's texture (`WGPUSharedTexture`) `id`: a bind group is made for it and the sprite path draws it; the pixels
    /// are not copied. It may be RGBA8 or half floats (a picture kept finer than the window shows).
    func adoptShared(_ id: TextureID, _ shared: WGPUSharedTexture) {
        guard [WGPUTextureFormat_RGBA8Unorm, WGPUTextureFormat_RGBA16Float].contains(shared.format), ensureSpriteResources() else { return }
        var entries = [WGPUBindGroupEntry(), WGPUBindGroupEntry()]
        entries[0].binding = 0
        entries[0].textureView = shared.view
        entries[1].binding = 1
        entries[1].sampler = spriteSampler
        let bindGroup = entries.withUnsafeBufferPointer { pointer -> WGPUBindGroup? in
            var descriptor = WGPUBindGroupDescriptor()
            descriptor.layout = spriteBindGroupLayout
            descriptor.entryCount = pointer.count
            descriptor.entries = pointer.baseAddress
            return wgpuDeviceCreateBindGroup(device, &descriptor)
        }
        guard let bindGroup else { return }
        textures[id.rawValue]?.release()
        textures[id.rawValue] = TextureRecord(texture: shared.texture, view: shared.view, bindGroup: bindGroup, external: shared)
    }

    public func hasTexture(_ id: TextureID) -> Bool { textures[id.rawValue] != nil }

    public func render(_ frame: CompiledFrame) { render(frame, time: 0) }

    /// Reports the pixel size of the surface's real drawable. It must read the
    /// platform layer itself: the size the renderer was configured with can be stale,
    /// because whatever owns the view may resize the drawable on its own at any time.
    public var drawableSizeProvider: (() -> (width: UInt32, height: UInt32)?)?

    /// Whether `frame` was laid out for a different size than the surface's drawable has
    /// right now. Such a frame must not be drawn: its scissors would reach past the
    /// drawable and Metal validation aborts the process. Hosts rebuild the frame.
    /// Always false when the frame or the surface does not know its size.
    public func isStale(_ frame: CompiledFrame) -> Bool {
        guard frame.framebufferWidth > 0, frame.framebufferHeight > 0,
              let actual = drawableSizeProvider?() else { return false }
        return actual.width != frame.framebufferWidth || actual.height != frame.framebufferHeight
    }

    /// Draws `frame`, unless it is stale (see `isStale`); a stale frame is dropped before a
    /// drawable is acquired, so nothing is left unpresented.
    public func render(_ frame: CompiledFrame, time: Float) {
        guard !isStale(frame) else { return }
        withDrawable { surfaceView, encoder, surfaceSize in
            encodeFrame(frame, time: time, into: surfaceView, surfaceSize: surfaceSize, encoder: encoder)
        }
    }

    /// Draws `frame` into `target`, a `width`×`height` texture that is not the surface (a picture a window shows in turn
    /// with others), and submits it. With `areas`, `target` already holds the picture of a frame this one differs from only
    /// there, and only they are drawn again; nil draws it whole. Says whether it was submitted.
    @discardableResult
    public func draw(_ frame: CompiledFrame, into target: WGPUTextureView, width: UInt32, height: UInt32,
                     areas: [PixelRect]?, time: Float = 0) -> Bool {
        _ = ensureSpriteResources()
        guard let encoder = wgpuDeviceCreateCommandEncoder(device, nil) else { return false }
        defer { wgpuCommandEncoderRelease(encoder) }
        let size = PassSize(width: width, height: height)
        // What moves on its own, a post pass, or a background that lets what is under it through is drawn whole.
        let simple = frame.x3d.isEmpty && frame.shaderLayers.isEmpty && frame.laserPreviews.isEmpty && frame.shaderRegions.isEmpty
            && postIntensity * frame.postIntensity == 0 && frame.background.alpha >= 1
        if let areas, simple {
            prepare(frame, time: time)
            writeBackdrop(frame.background)
            drawScene(frame, geometry: GeometryBuffers(shapes: vertexBuffer, sprites: spriteVertexBuffer, fonts: fontVertexBuffer),
                      into: target, targetSize: size, encoder: encoder, clear: nil, time: time, depth: 0, areas: areas)
        } else {
            encodeFrame(frame, time: time, into: target, surfaceSize: size, encoder: encoder)
        }
        guard let commandBuffer = wgpuCommandEncoderFinish(encoder, nil) else { return false }
        var submitted: WGPUCommandBuffer? = commandBuffer
        withUnsafePointer(to: &submitted) { wgpuQueueSubmit(queue, 1, $0) }
        wgpuCommandBufferRelease(commandBuffer)
        return true
    }

    /// What every frame's drawing starts from: last frame's passing resources let go, the clock moved on, its geometry uploaded.
    private func prepare(_ frame: CompiledFrame, time: Float) {
        releaseTransientPostResources()
        releaseTransientGeometryBuffers()
        x3dDepthInfo = nil
        advanceX3DClock(time)
        _ = upload(frame.shapeVertices, into: &vertexBuffer, capacity: &vertexBufferCapacity, held: &heldShapeVertices)
        _ = upload(frame.spriteVertices, into: &spriteVertexBuffer, capacity: &spriteVertexBufferCapacity, held: &heldSpriteVertices)
        _ = upload(frame.fontVertices, into: &fontVertexBuffer, capacity: &fontVertexBufferCapacity, held: &heldFontVertices)
    }

    private func encodeFrame(_ frame: CompiledFrame, time: Float,
                             into surfaceView: WGPUTextureView, surfaceSize: PassSize,
                             encoder: WGPUCommandEncoder) {
        prepare(frame, time: time)

        let effectiveIntensity = postIntensity * frame.postIntensity
        let usePost = (effectiveIntensity > 0 || !frame.shaderRegions.isEmpty || !frame.shaderLayers.isEmpty || !frame.x3d.isEmpty)
            && ensurePostResources()
        let drawsToScene = usePost && sceneView != nil
        let sceneTarget = drawsToScene ? sceneView! : surfaceView
        let sceneTargetSize = drawsToScene ? configuredSize : surfaceSize

        let rootGeometry = GeometryBuffers(shapes: vertexBuffer, sprites: spriteVertexBuffer, fonts: fontVertexBuffer)
        drawScene(frame, geometry: rootGeometry, into: sceneTarget, targetSize: sceneTargetSize, encoder: encoder,
                  clear: frame.background, time: time, depth: 0)
        if usePost, let sceneView {
            runPost(into: surfaceView, sceneView: sceneView, time: time,
                    intensity: effectiveIntensity, regions: frame.shaderRegions, encoder: encoder)
        }
    }

    /// Renders `frame` into an offscreen `width`×`height` target through the
    /// exact pipelines the window uses (sprite/SDF-font/post/shader layers) and
    /// returns tightly packed, top-down **RGBA8** pixels. Blocks until the GPU
    /// finishes. Sprite/font textures must already be registered.
    public func renderToImage(_ frame: CompiledFrame, width: Int, height: Int, time: Float = 0) -> [UInt8]? {
        guard width > 0, height > 0 else { return nil }
        // Sprite/font pipelines are built lazily; a text-only frame needs them.
        _ = ensureSpriteResources()
        configure(width: UInt32(width), height: UInt32(height))

        var descriptor = WGPUTextureDescriptor()
        descriptor.usage = WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_CopySrc
        descriptor.dimension = WGPUTextureDimension_2D
        descriptor.size = WGPUExtent3D(width: UInt32(width), height: UInt32(height), depthOrArrayLayers: 1)
        descriptor.format = surfaceFormat
        descriptor.mipLevelCount = 1
        descriptor.sampleCount = 1
        guard let target = wgpuDeviceCreateTexture(device, &descriptor) else { return nil }
        defer { wgpuTextureRelease(target) }
        guard let view = wgpuTextureCreateView(target, nil) else { return nil }
        defer { wgpuTextureViewRelease(view) }

        // Copy rows must start on a 256-byte boundary.
        let packedRow = width * 4
        let paddedRow = (packedRow + 255) / 256 * 256
        var bufferDescriptor = WGPUBufferDescriptor()
        bufferDescriptor.usage = WGPUBufferUsage_MapRead | WGPUBufferUsage_CopyDst
        bufferDescriptor.size = UInt64(paddedRow * height)
        guard let readback = wgpuDeviceCreateBuffer(device, &bufferDescriptor) else { return nil }
        defer { wgpuBufferRelease(readback) }

        guard let encoder = wgpuDeviceCreateCommandEncoder(device, nil) else { return nil }
        defer { wgpuCommandEncoderRelease(encoder) }
        encodeFrame(frame, time: time, into: view,
                    surfaceSize: PassSize(width: UInt32(width), height: UInt32(height)), encoder: encoder)

        var source = WGPUTexelCopyTextureInfo()
        source.texture = target
        source.mipLevel = 0
        source.origin = WGPUOrigin3D(x: 0, y: 0, z: 0)
        source.aspect = WGPUTextureAspect_All
        var destination = WGPUTexelCopyBufferInfo()
        destination.buffer = readback
        destination.layout.offset = 0
        destination.layout.bytesPerRow = UInt32(paddedRow)
        destination.layout.rowsPerImage = UInt32(height)
        var extent = WGPUExtent3D(width: UInt32(width), height: UInt32(height), depthOrArrayLayers: 1)
        wgpuCommandEncoderCopyTextureToBuffer(encoder, &source, &destination, &extent)

        guard let commandBuffer = wgpuCommandEncoderFinish(encoder, nil) else { return nil }
        var submitted: WGPUCommandBuffer? = commandBuffer
        withUnsafePointer(to: &submitted) { wgpuQueueSubmit(queue, 1, $0) }
        wgpuCommandBufferRelease(commandBuffer)

        guard mapSync(readback, size: paddedRow * height),
              let mapped = wgpuBufferGetConstMappedRange(readback, 0, paddedRow * height) else { return nil }
        defer { wgpuBufferUnmap(readback) }
        let bytes = mapped.assumingMemoryBound(to: UInt8.self)

        // BGRA (surface format) → RGBA, dropping the row padding.
        var out = [UInt8](repeating: 0, count: packedRow * height)
        for y in 0..<height {
            let src = bytes + y * paddedRow
            let dst = y * packedRow
            for x in 0..<width {
                out[dst + x * 4] = src[x * 4 + 2]
                out[dst + x * 4 + 1] = src[x * 4 + 1]
                out[dst + x * 4 + 2] = src[x * 4]
                out[dst + x * 4 + 3] = src[x * 4 + 3]
            }
        }
        return out
    }

    /// The pixels of a worker's texture (RGBA8, rows from the top), read back and waited for. For tests and tools: a window never
    /// reads a preview back.
    public func readPixels(of shared: WGPUSharedTexture) -> [UInt8]? {
        guard shared.format == WGPUTextureFormat_RGBA8Unorm, shared.context.device == device else { return nil }
        let width = shared.width, height = shared.height
        let packedRow = width * 4
        let paddedRow = (packedRow + 255) / 256 * 256
        var bufferDescriptor = WGPUBufferDescriptor()
        bufferDescriptor.usage = WGPUBufferUsage_MapRead | WGPUBufferUsage_CopyDst
        bufferDescriptor.size = UInt64(paddedRow * height)
        guard let readback = wgpuDeviceCreateBuffer(device, &bufferDescriptor) else { return nil }
        defer { wgpuBufferRelease(readback) }
        guard let encoder = wgpuDeviceCreateCommandEncoder(device, nil) else { return nil }
        defer { wgpuCommandEncoderRelease(encoder) }
        var source = WGPUTexelCopyTextureInfo()
        source.texture = shared.texture
        source.aspect = WGPUTextureAspect_All
        var destination = WGPUTexelCopyBufferInfo()
        destination.buffer = readback
        destination.layout.bytesPerRow = UInt32(paddedRow)
        destination.layout.rowsPerImage = UInt32(height)
        var extent = WGPUExtent3D(width: UInt32(width), height: UInt32(height), depthOrArrayLayers: 1)
        wgpuCommandEncoderCopyTextureToBuffer(encoder, &source, &destination, &extent)
        guard let commandBuffer = wgpuCommandEncoderFinish(encoder, nil) else { return nil }
        var submitted: WGPUCommandBuffer? = commandBuffer
        withUnsafePointer(to: &submitted) { wgpuQueueSubmit(queue, 1, $0) }
        wgpuCommandBufferRelease(commandBuffer)
        guard mapSync(readback, size: paddedRow * height),
              let mapped = wgpuBufferGetConstMappedRange(readback, 0, paddedRow * height) else { return nil }
        defer { wgpuBufferUnmap(readback) }
        let bytes = mapped.assumingMemoryBound(to: UInt8.self)
        var out = [UInt8](repeating: 0, count: packedRow * height)
        for y in 0..<height { for x in 0..<packedRow { out[y * packedRow + x] = bytes[y * paddedRow + x] } }
        return out
    }

    /// Encodes and submits `frame` offscreen without reading it back, so
    /// headless callers can advance stateful X3D programs cheaply.
    public func advanceOffscreen(_ frame: CompiledFrame, width: Int, height: Int, time: Float) {
        guard width > 0, height > 0 else { return }
        _ = ensureSpriteResources()
        configure(width: UInt32(width), height: UInt32(height))
        var descriptor = WGPUTextureDescriptor()
        descriptor.usage = WGPUTextureUsage_RenderAttachment
        descriptor.dimension = WGPUTextureDimension_2D
        descriptor.size = WGPUExtent3D(width: UInt32(width), height: UInt32(height), depthOrArrayLayers: 1)
        descriptor.format = surfaceFormat
        descriptor.mipLevelCount = 1
        descriptor.sampleCount = 1
        guard let target = wgpuDeviceCreateTexture(device, &descriptor) else { return }
        defer { wgpuTextureRelease(target) }
        guard let view = wgpuTextureCreateView(target, nil) else { return }
        defer { wgpuTextureViewRelease(view) }
        guard let encoder = wgpuDeviceCreateCommandEncoder(device, nil) else { return }
        defer { wgpuCommandEncoderRelease(encoder) }
        encodeFrame(frame, time: time, into: view,
                    surfaceSize: PassSize(width: UInt32(width), height: UInt32(height)), encoder: encoder)
        guard let commandBuffer = wgpuCommandEncoderFinish(encoder, nil) else { return }
        var submitted: WGPUCommandBuffer? = commandBuffer
        withUnsafePointer(to: &submitted) { wgpuQueueSubmit(queue, 1, $0) }
        wgpuCommandBufferRelease(commandBuffer)
        _ = wgpuDevicePoll(device, 1, nil)
    }

    private final class MapBox { var status = WGPUMapAsyncStatus_Error; var done = false }

    /// `wgpuBufferMapAsync` made synchronous: poll the device until the map
    /// callback fires.
    func mapSync(_ buffer: WGPUBuffer, size: Int) -> Bool {
        let box = MapBox()
        var info = WGPUBufferMapCallbackInfo()
        info.mode = WGPUCallbackMode_AllowProcessEvents
        info.callback = { status, _, ud1, _ in
            let box = Unmanaged<MapBox>.fromOpaque(ud1!).takeUnretainedValue()
            box.status = status
            box.done = true
        }
        info.userdata1 = Unmanaged.passUnretained(box).toOpaque()
        _ = wgpuBufferMapAsync(buffer, WGPUMapMode_Read, 0, size, info)
        var spins = 0
        while !box.done && spins < 100_000 {
            _ = wgpuDevicePoll(device, 1, nil)
            wgpuInstanceProcessEvents(instance)
            spins += 1
        }
        return box.done && box.status == WGPUMapAsyncStatus_Success
    }

    func drawScene(
        _ frame: CompiledFrame,
        geometry: GeometryBuffers,
        into targetView: WGPUTextureView,
        targetSize: PassSize,
        encoder: WGPUCommandEncoder,
        clear: RenderColor?,
        time: Float,
        depth: Int,
        areas: [PixelRect]? = nil
    ) {
        func beginPass(load: Bool) -> WGPURenderPassEncoder? {
            var attachment = WGPURenderPassColorAttachment()
            attachment.view = targetView
            attachment.depthSlice = UInt32.max
            attachment.loadOp = load ? WGPULoadOp_Load : WGPULoadOp_Clear
            attachment.storeOp = WGPUStoreOp_Store
            let clearColor = clear ?? RenderColor(0, 0, 0, 0)
            attachment.clearValue = WGPUColor(
                r: Double(clearColor.red), g: Double(clearColor.green),
                b: Double(clearColor.blue), a: Double(clearColor.alpha)
            )
            // Named so a GPU trace tells the passes apart.
            let name = depth > 0 ? "scene: a layer" : areas == nil ? "scene: whole" : "scene: places drawn again"
            return withUnsafePointer(to: &attachment) { attachmentPointer in
                withWGPUString(name) { label in
                    var descriptor = WGPURenderPassDescriptor()
                    descriptor.label = label
                    descriptor.colorAttachmentCount = 1
                    descriptor.colorAttachments = attachmentPointer
                    return wgpuCommandEncoderBeginRenderPass(encoder, &descriptor)
                }
            }
        }
        var pass = beginPass(load: clear == nil)
        guard pass != nil else { return }
        // What the pass is set to, so a draw sets only what differs from the draw before it.
        var setPipeline: WGPURenderPipeline?, setBuffer: WGPUBuffer?, setGroup: WGPUBindGroup?, setScissor: PixelRect??
        func forget() { setPipeline = nil; setBuffer = nil; setGroup = nil; setScissor = nil }
        func use(_ pass: WGPURenderPassEncoder, _ pipeline: WGPURenderPipeline, _ buffer: WGPUBuffer, group: WGPUBindGroup? = nil,
                 scissor: PixelRect?) {
            if setPipeline != pipeline { wgpuRenderPassEncoderSetPipeline(pass, pipeline); setPipeline = pipeline; setGroup = nil }
            if let group, setGroup != group { wgpuRenderPassEncoderSetBindGroup(pass, 0, group, 0, nil); setGroup = group }
            if setBuffer != buffer { wgpuRenderPassEncoderSetVertexBuffer(pass, 0, buffer, 0, UInt64.max); setBuffer = buffer }
            if setScissor != .some(scissor) { applyScissor(pass, scissor, in: targetSize); setScissor = .some(scissor) }
        }
        // Each place drawn again: its backdrop, then every draw that reaches it, cut to it. Nil: the whole target once.
        let places: [PixelRect?] = areas.map { $0.map { Optional($0) } } ?? [nil]
        let reaches = areas == nil ? [] : Self.reaches(of: frame, in: targetSize)
        for place in places {
            if let place, let activePass = pass, let backdropBuffer {
                use(activePass, pipeline, backdropBuffer, scissor: place)
                wgpuRenderPassEncoderDraw(activePass, 6, 1, 0, 0)
            }
            /// The draw's own scissor cut to the place; nil when nothing of it is left.
            func cut(_ scissor: PixelRect?) -> PixelRect?? {
                guard let place else { return .some(scissor) }
                guard let scissor else { return .some(place) }
                let x0 = max(place.x, scissor.x), y0 = max(place.y, scissor.y)
                let x1 = min(place.x + place.width, scissor.x + scissor.width), y1 = min(place.y + place.height, scissor.y + scissor.height)
                return x0 < x1 && y0 < y1 ? .some(PixelRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)) : nil
            }
            for (index, draw) in frame.draws.enumerated() {
                guard let activePass = pass else { return }
                if let place, index < reaches.count, let reach = reaches[index], !reach.touches(place) { continue }
                switch draw {
                case .shapes(let range, let scissor):
                    guard let vertexBuffer = geometry.shapes, !range.isEmpty, let scissor = cut(scissor) else { continue }
                    use(activePass, pipeline, vertexBuffer, scissor: scissor)
                    wgpuRenderPassEncoderDraw(activePass, UInt32(range.count), 1, UInt32(range.lowerBound), 0)
                case .lines(let range, let scissor):
                    guard let vertexBuffer = geometry.shapes, !range.isEmpty, let scissor = cut(scissor) else { continue }
                    if linePipeline == nil {
                        linePipeline = Self.makePipeline(device: device, shader: shader, format: surfaceFormat, topology: WGPUPrimitiveTopology_LineList)
                    }
                    guard let linePipeline else { continue }
                    use(activePass, linePipeline, vertexBuffer, scissor: scissor)
                    wgpuRenderPassEncoderDraw(activePass, UInt32(range.count), 1, UInt32(range.lowerBound), 0)
                case .sprite(let textureID, let range, let scissor):
                    guard let spritePipeline, let spriteVertexBuffer = geometry.sprites, !range.isEmpty,
                          let record = textures[textureID.rawValue], let scissor = cut(scissor) else { continue }
                    use(activePass, spritePipeline, spriteVertexBuffer, group: record.bindGroup, scissor: scissor)
                    wgpuRenderPassEncoderDraw(activePass, UInt32(range.count), 1, UInt32(range.lowerBound), 0)
                case .laserPreview(let index):
                    guard frame.laserPreviews.indices.contains(index),
                          let activePass = pass,
                          let gpu = ensureLaserPreviewBuffers(index, frame.laserPreviews[index],
                              targetSize: targetSize, transient: depth > 0),
                          ensureLaserPreviewPipeline() else { continue }
                    wgpuRenderPassEncoderSetPipeline(activePass, laserPreviewPipeline)
                    wgpuRenderPassEncoderSetBindGroup(activePass, 0, gpu.bindGroup, 0, nil)
                    wgpuRenderPassEncoderSetVertexBuffer(activePass, 0, gpu.instance, 0, UInt64(gpu.instanceCapacity))
                    wgpuRenderPassEncoderSetVertexBuffer(activePass, 1, gpu.ranges, 0, UInt64(gpu.rangeCapacity))
                    applyScissor(activePass, frame.laserPreviews[index].clip, in: targetSize)
                    let shapes = frame.laserPreviews[index].shapes
                    var batchStart = 0
                    while batchStart < shapes.count {
                        let count = shapes[batchStart].range.count
                        var batchEnd = batchStart + 1
                        while batchEnd < shapes.count && shapes[batchEnd].range.count == count { batchEnd += 1 }
                        // a one-vertex shape draws as a four-vertex cross, longer ones as a line per pair and a last pair of their own
                        // (which only shows when the shape ends on a rest, see the shader)
                        let vertexCount = count >= 2 ? count * 2 : 4
                        wgpuRenderPassEncoderDraw(activePass, UInt32(vertexCount),
                            UInt32(batchEnd - batchStart), 0, UInt32(batchStart))
                        batchStart = batchEnd
                    }
                    forget()
                case .font(let textureID, let range, let scissor):
                    guard let fontPipeline, let fontVertexBuffer = geometry.fonts, !range.isEmpty,
                          let record = textures[textureID.rawValue], let scissor = cut(scissor) else { continue }
                    use(activePass, fontPipeline, fontVertexBuffer, group: record.bindGroup, scissor: scissor)
                    wgpuRenderPassEncoderDraw(activePass, UInt32(range.count), 1, UInt32(range.lowerBound), 0)
                case .material:
                    // The command path preserves material order now. Execution
                    // belongs to the forthcoming XUI-native material renderer.
                    continue
                case .x3d(let index):
                    guard frame.x3d.indices.contains(index), frame.x3d[index].drawsAnything, let activePass = pass else { continue }
                    wgpuRenderPassEncoderEnd(activePass)
                    pass = nil
                    encodeX3D(frame.x3d[index], parent: targetView, parentSize: targetSize, encoder: encoder, depth: depth)
                    pass = beginPass(load: true)
                    forget()
                    guard pass != nil else { return }
                case .shaderLayer(let index):
                    guard frame.shaderLayers.indices.contains(index), let activePass = pass else { continue }
                    wgpuRenderPassEncoderEnd(activePass)
                    pass = nil
                    let layer = frame.shaderLayers[index]
                    guard let target = ensureShaderLayerTarget(at: depth) else { return }
                    let layerGeometry = makeTransientGeometryBuffers(for: layer.frame)
                    let outerDepth = x3dDepthInfo
                    x3dDepthInfo = nil
                    drawScene(layer.frame, geometry: layerGeometry, into: target.view, targetSize: configuredSize,
                              encoder: encoder, clear: RenderColor(0, 0, 0, 0), time: time, depth: depth + 1)
                    runLayerPost(into: targetView, targetSize: targetSize, sourceView: target.view, time: time,
                                 layer: layer, encoder: encoder)
                    x3dDepthInfo = x3dDepthInfo ?? outerDepth
                    pass = beginPass(load: true)
                    forget()
                    guard pass != nil else { return }
                }
            }
        }
        if let pass {
            wgpuRenderPassEncoderEnd(pass)
            wgpuRenderPassEncoderRelease(pass)
        }
    }

    /// The pixels a draw's vertices fall in, and a little around them (a line has a width, a glyph a soft edge).
    private struct Reach {
        var x0: Float, y0: Float, x1: Float, y1: Float
        func touches(_ place: PixelRect) -> Bool {
            x0 < Float(place.x + place.width) && x1 > Float(place.x) && y0 < Float(place.y + place.height) && y1 > Float(place.y)
        }
    }

    /// Where each of `frame`'s draws falls in a target of `size`; nil for a draw that is not vertices of the frame's own lists.
    private static func reaches(of frame: CompiledFrame, in size: PassSize) -> [Reach?] {
        let width = Float(size.width), height = Float(size.height), around: Float = 2
        func reach(_ vertices: [Float], _ range: Range<Int>, _ stride: Int) -> Reach? {
            guard !range.isEmpty, range.lowerBound >= 0, range.upperBound * stride <= vertices.count else { return nil }
            return vertices.withUnsafeBufferPointer { floats in
                var minX = Float.infinity, minY = Float.infinity, maxX = -Float.infinity, maxY = -Float.infinity
                var at = range.lowerBound * stride
                let end = range.upperBound * stride
                while at < end {
                    let x = floats[at], y = floats[at + 1]
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                    at += stride
                }
                guard minX <= maxX, minY <= maxY, minX.isFinite, maxX.isFinite, minY.isFinite, maxY.isFinite else { return nil }
                return Reach(x0: (minX + 1) / 2 * width - around, y0: (1 - maxY) / 2 * height - around,
                             x1: (maxX + 1) / 2 * width + around, y1: (1 - minY) / 2 * height + around)
            }
        }
        return frame.draws.map { draw in
            switch draw {
            case .shapes(let range, _), .lines(let range, _): reach(frame.shapeVertices, range, 6)
            case .sprite(_, let range, _): reach(frame.spriteVertices, range, 8)
            case .font(_, let range, _): reach(frame.fontVertices, range, 14)
            default: nil
            }
        }
    }

    /// The backdrop in `color`, written only when it changes.
    private func writeBackdrop(_ color: RenderColor) {
        let stride = MemoryLayout<Float>.stride
        if backdropBuffer == nil {
            var descriptor = WGPUBufferDescriptor()
            descriptor.usage = WGPUBufferUsage_Vertex | WGPUBufferUsage_CopyDst
            descriptor.size = UInt64(36 * stride)
            backdropBuffer = wgpuDeviceCreateBuffer(device, &descriptor)
            backdropColor = nil
        }
        guard let backdropBuffer, backdropColor != color else { return }
        backdropColor = color
        let corners: [(Float, Float)] = [(-1, -1), (1, -1), (1, 1), (-1, -1), (1, 1), (-1, 1)]
        let floats = corners.flatMap { [$0.0, $0.1, color.red, color.green, color.blue, color.alpha] }
        floats.withUnsafeBytes { wgpuQueueWriteBuffer(queue, backdropBuffer, 0, $0.baseAddress, $0.count) }
    }

    private func runPost(
        into surfaceView: WGPUTextureView,
        sceneView: WGPUTextureView,
        time: Float,
        intensity: Float,
        regions: [CompiledShaderRegion],
        encoder: WGPUCommandEncoder
    ) {
        guard let postPipeline, let postUniformBuffer, let postSampler, let postBindGroupLayout else { return }
        var uniforms = Array(repeating: Float(0), count: Self.postUniformFloatCount)
        uniforms[0] = Float(configuredWidth)
        uniforms[1] = Float(configuredHeight)
        uniforms[2] = time
        uniforms[3] = intensity
        uniforms[4] = Float(min(regions.count, Self.maxShaderRegions))
        writeDepthConstants(into: &uniforms)
        for (index, region) in regions.prefix(Self.maxShaderRegions).enumerated() {
            let base = Self.postHeaderFloatCount + index * Self.effectFloatCount
            uniforms[base] = Float(region.rect.x)
            uniforms[base + 1] = Float(region.rect.y)
            uniforms[base + 2] = Float(region.rect.width)
            uniforms[base + 3] = Float(region.rect.height)
            for (offset, value) in region.shader.uniforms.values.prefix(12).enumerated() {
                uniforms[base + 4 + offset] = value
            }
            uniforms[base + 16] = Self.shaderKind(for: region.shader.key)
        }
        uniforms[5] = 0
        uniforms.withUnsafeBytes { wgpuQueueWriteBuffer(queue, postUniformBuffer, 0, $0.baseAddress, $0.count) }
        guard let postBindGroup = makePostBindGroup(layout: postBindGroupLayout, source: sceneView,
                                                    sampler: postSampler, uniform: postUniformBuffer) else { return }
        transientPostBindGroups.append(postBindGroup)

        var attachment = WGPURenderPassColorAttachment()
        attachment.view = surfaceView
        attachment.depthSlice = UInt32.max
        attachment.loadOp = WGPULoadOp_Clear
        attachment.storeOp = WGPUStoreOp_Store
        attachment.clearValue = WGPUColor(r: 0, g: 0, b: 0, a: 1)
        withUnsafePointer(to: &attachment) { attachmentPointer in
            var passDescriptor = WGPURenderPassDescriptor()
            passDescriptor.colorAttachmentCount = 1
            passDescriptor.colorAttachments = attachmentPointer
            guard let pass = wgpuCommandEncoderBeginRenderPass(encoder, &passDescriptor) else { return }
            wgpuRenderPassEncoderSetPipeline(pass, postPipeline)
            wgpuRenderPassEncoderSetBindGroup(pass, 0, postBindGroup, 0, nil)
            wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0)
            wgpuRenderPassEncoderEnd(pass)
            wgpuRenderPassEncoderRelease(pass)
        }
    }

    /// Linearising constants for the scene depth, so a post shader can turn depth back into a distance from the camera.
    private func writeDepthConstants(into uniforms: inout [Float]) {
        if let info = x3dDepthInfo {
            uniforms[6] = info.a
            uniforms[7] = info.b
            uniforms[8] = info.focus
        }
    }

    /// The bind group every post draw uses: the picture, a sampler, the uniforms and the scene depth (a 1×1 stand-in without one).
    private func makePostBindGroup(layout: WGPUBindGroupLayout, source: WGPUTextureView, sampler: WGPUSampler,
                                   uniform: WGPUBuffer) -> WGPUBindGroup? {
        guard let depthView = x3dDepthInfo?.view ?? ensureDummyDepth() else { return nil }
        var entries = [WGPUBindGroupEntry(), WGPUBindGroupEntry(), WGPUBindGroupEntry(), WGPUBindGroupEntry()]
        entries[0].binding = 0; entries[0].textureView = source
        entries[1].binding = 1; entries[1].sampler = sampler
        entries[2].binding = 2; entries[2].buffer = uniform
        entries[2].size = UInt64(Self.postUniformFloatCount * MemoryLayout<Float>.stride)
        entries[3].binding = 3; entries[3].textureView = depthView
        return entries.withUnsafeBufferPointer { pointer -> WGPUBindGroup? in
            var descriptor = WGPUBindGroupDescriptor()
            descriptor.layout = layout
            descriptor.entryCount = pointer.count
            descriptor.entries = pointer.baseAddress
            return wgpuDeviceCreateBindGroup(device, &descriptor)
        }
    }

    private func ensureDummyDepth() -> WGPUTextureView? {
        if let postDummyDepthView { return postDummyDepthView }
        var descriptor = WGPUTextureDescriptor()
        descriptor.usage = WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding
        descriptor.dimension = WGPUTextureDimension_2D
        descriptor.size = WGPUExtent3D(width: 1, height: 1, depthOrArrayLayers: 1)
        descriptor.format = WGPUTextureFormat_Depth32Float
        descriptor.mipLevelCount = 1
        descriptor.sampleCount = 1
        guard let texture = wgpuDeviceCreateTexture(device, &descriptor),
              let view = wgpuTextureCreateView(texture, nil) else { return nil }
        postDummyDepthTexture = texture
        postDummyDepthView = view
        return view
    }

    /// Apply one `.layer` shader to an isolated transparent texture and alpha
    /// composite it over the already-painted parent target.
    func runLayerPost(
        into targetView: WGPUTextureView,
        targetSize: PassSize,
        sourceView: WGPUTextureView,
        time: Float,
        layer: CompiledShaderLayer,
        encoder: WGPUCommandEncoder
    ) {
        guard let postPipeline, let postSampler, let postBindGroupLayout else { return }
        var uniforms = Array(repeating: Float(0), count: Self.postUniformFloatCount)
        uniforms[0] = Float(configuredWidth)
        uniforms[1] = Float(configuredHeight)
        uniforms[2] = time
        uniforms[4] = 1
        uniforms[5] = 1
        writeDepthConstants(into: &uniforms)
        let first = Self.postHeaderFloatCount
        uniforms[first] = Float(layer.rect.x)
        uniforms[first + 1] = Float(layer.rect.y)
        uniforms[first + 2] = Float(layer.rect.width)
        uniforms[first + 3] = Float(layer.rect.height)
        for (offset, value) in layer.shader.uniforms.values.prefix(12).enumerated() {
            uniforms[first + 4 + offset] = value
        }
        uniforms[first + 16] = Self.shaderKind(for: layer.shader.key)

        var bufferDescriptor = WGPUBufferDescriptor()
        bufferDescriptor.usage = WGPUBufferUsage_Uniform | WGPUBufferUsage_CopyDst
        bufferDescriptor.size = UInt64(Self.postUniformFloatCount * MemoryLayout<Float>.stride)
        guard let uniform = wgpuDeviceCreateBuffer(device, &bufferDescriptor) else { return }
        uniforms.withUnsafeBytes { wgpuQueueWriteBuffer(queue, uniform, 0, $0.baseAddress, $0.count) }

        let bindGroup = makePostBindGroup(layout: postBindGroupLayout, source: sourceView, sampler: postSampler, uniform: uniform)
        guard let bindGroup else { wgpuBufferRelease(uniform); return }
        transientPostUniformBuffers.append(uniform)
        transientPostBindGroups.append(bindGroup)

        var attachment = WGPURenderPassColorAttachment()
        attachment.view = targetView
        attachment.depthSlice = UInt32.max
        attachment.loadOp = WGPULoadOp_Load
        attachment.storeOp = WGPUStoreOp_Store
        withUnsafePointer(to: &attachment) { attachmentPointer in
            var descriptor = WGPURenderPassDescriptor()
            descriptor.colorAttachmentCount = 1
            descriptor.colorAttachments = attachmentPointer
            guard let pass = wgpuCommandEncoderBeginRenderPass(encoder, &descriptor) else { return }
            wgpuRenderPassEncoderSetPipeline(pass, postPipeline)
            wgpuRenderPassEncoderSetBindGroup(pass, 0, bindGroup, 0, nil)
            applyScissor(pass, layer.rect, in: targetSize)
            wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0)
            wgpuRenderPassEncoderEnd(pass)
            wgpuRenderPassEncoderRelease(pass)
        }
    }

    func ensureShaderLayerTarget(at depth: Int) -> LayerTarget? {
        while shaderLayerTargets.count <= depth {
            var descriptor = WGPUTextureDescriptor()
            descriptor.usage = WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding
            descriptor.dimension = WGPUTextureDimension_2D
            descriptor.size = WGPUExtent3D(width: configuredWidth, height: configuredHeight, depthOrArrayLayers: 1)
            descriptor.format = surfaceFormat
            descriptor.mipLevelCount = 1
            descriptor.sampleCount = 1
            guard let texture = wgpuDeviceCreateTexture(device, &descriptor) else { return nil }
            guard let view = wgpuTextureCreateView(texture, nil) else {
                wgpuTextureRelease(texture)
                return nil
            }
            shaderLayerTargets.append(LayerTarget(texture: texture, view: view))
        }
        return shaderLayerTargets[depth]
    }

    private func releaseShaderLayerTargets() {
        for target in shaderLayerTargets {
            wgpuTextureViewRelease(target.view)
            wgpuTextureRelease(target.texture)
        }
        shaderLayerTargets.removeAll(keepingCapacity: false)
    }

    private func releaseTransientPostResources() {
        for bindGroup in transientPostBindGroups { wgpuBindGroupRelease(bindGroup) }
        for buffer in transientPostUniformBuffers { wgpuBufferRelease(buffer) }
        transientPostBindGroups.removeAll(keepingCapacity: true)
        transientPostUniformBuffers.removeAll(keepingCapacity: true)
    }

    func makeTransientGeometryBuffers(for frame: CompiledFrame) -> GeometryBuffers {
        GeometryBuffers(
            shapes: makeTransientVertexBuffer(frame.shapeVertices),
            sprites: makeTransientVertexBuffer(frame.spriteVertices),
            fonts: makeTransientVertexBuffer(frame.fontVertices)
        )
    }

    private func makeTransientVertexBuffer(_ values: [Float]) -> WGPUBuffer? {
        guard !values.isEmpty else { return nil }
        var descriptor = WGPUBufferDescriptor()
        descriptor.usage = WGPUBufferUsage_Vertex | WGPUBufferUsage_CopyDst
        descriptor.size = UInt64(values.count * MemoryLayout<Float>.stride)
        guard let buffer = wgpuDeviceCreateBuffer(device, &descriptor) else { return nil }
        values.withUnsafeBytes { wgpuQueueWriteBuffer(queue, buffer, 0, $0.baseAddress, $0.count) }
        transientGeometryBuffers.append(buffer)
        return buffer
    }

    private func releaseTransientGeometryBuffers() {
        for buffer in transientGeometryBuffers { wgpuBufferRelease(buffer) }
        transientGeometryBuffers.removeAll(keepingCapacity: true)
    }

    private func ensureLaserPreviewBuffers(_ index: Int, _ preview: CompiledLaserPreview,
                                           targetSize: PassSize, transient: Bool) -> LaserPreviewGPURecord? {
        guard !preview.vertices.isEmpty, preview.modes.count == preview.vertices.count / 8,
              !preview.shapes.isEmpty, let groupLayout = ensureLaserPreviewBindGroupLayout() else { return nil }
        var instances: [Float] = []
        var ranges: [UInt32] = []
        instances.reserveCapacity(preview.shapes.count * 28)
        ranges.reserveCapacity(preview.shapes.count * 2)
        for shape in preview.shapes {
            let rect = shape.rect
            instances.append(contentsOf: shape.matrix)
            instances.append(Float(rect.x) / Float(max(1, targetSize.width)))
            instances.append(Float(rect.y) / Float(max(1, targetSize.height)))
            instances.append(Float(rect.width) / Float(max(1, targetSize.width)))
            instances.append(Float(rect.height) / Float(max(1, targetSize.height)))
            instances.append(Float(rect.x)); instances.append(Float(rect.y))
            instances.append(Float(rect.width)); instances.append(Float(rect.height))
            instances.append(contentsOf: [shape.gamma, 0, 0, 0])
            ranges.append(UInt32(clamping: shape.range.lowerBound))
            ranges.append(UInt32(clamping: shape.range.count))
        }
        let modeWords = preview.modes.map { UInt32($0) }
        func makeBuffer(capacity: Int, usage: WGPUBufferUsage) -> WGPUBuffer? {
            var descriptor = WGPUBufferDescriptor()
            descriptor.usage = usage | WGPUBufferUsage_CopyDst
            descriptor.size = UInt64(max(16, capacity))
            return wgpuDeviceCreateBuffer(device, &descriptor)
        }
        func write<T>(_ values: [T], to buffer: WGPUBuffer) {
            values.withUnsafeBytes { wgpuQueueWriteBuffer(queue, buffer, 0, $0.baseAddress, $0.count) }
        }
        func makeBindGroup(vertices: WGPUBuffer, modes: WGPUBuffer,
                           vertexSize: Int, modeSize: Int) -> WGPUBindGroup? {
            var entries = [WGPUBindGroupEntry(), WGPUBindGroupEntry()]
            entries[0].binding = 0; entries[0].buffer = vertices
            entries[0].size = UInt64(max(16, vertexSize))
            entries[1].binding = 1; entries[1].buffer = modes
            entries[1].size = UInt64(max(16, modeSize))
            return entries.withUnsafeBufferPointer { pointer in
                var descriptor = WGPUBindGroupDescriptor()
                descriptor.layout = groupLayout
                descriptor.entryCount = pointer.count
                descriptor.entries = pointer.baseAddress
                return wgpuDeviceCreateBindGroup(device, &descriptor)
            }
        }
        if transient {
            let vertexBytes = preview.vertices.count * MemoryLayout<Float>.stride
            let modeBytes = modeWords.count * MemoryLayout<UInt32>.stride
            guard let vertices = makeBuffer(capacity: vertexBytes, usage: WGPUBufferUsage_Storage),
                  let modes = makeBuffer(capacity: modeBytes, usage: WGPUBufferUsage_Storage),
                  let instance = makeBuffer(capacity: instances.count * MemoryLayout<Float>.stride, usage: WGPUBufferUsage_Vertex),
                  let range = makeBuffer(capacity: ranges.count * MemoryLayout<UInt32>.stride, usage: WGPUBufferUsage_Vertex) else { return nil }
            write(preview.vertices, to: vertices); write(modeWords, to: modes)
            write(instances, to: instance); write(ranges, to: range)
            guard let bindGroup = makeBindGroup(vertices: vertices, modes: modes,
                                                vertexSize: vertexBytes, modeSize: modeBytes) else { return nil }
            transientGeometryBuffers.append(contentsOf: [vertices, modes, instance, range])
            transientPostBindGroups.append(bindGroup)
            return LaserPreviewGPURecord(vertices: vertices, vertexCapacity: vertexBytes,
                modes: modes, modeCapacity: modeBytes, instance: instance,
                instanceCapacity: instances.count * MemoryLayout<Float>.stride,
                ranges: range, rangeCapacity: ranges.count * MemoryLayout<UInt32>.stride,
                bindGroup: bindGroup)
        }
        while laserPreviewRecords.count <= index {
            let vertexCapacity = max(256, preview.vertices.count * MemoryLayout<Float>.stride)
            let modeCapacity = max(256, modeWords.count * MemoryLayout<UInt32>.stride)
            let instanceCapacity = max(256, instances.count * MemoryLayout<Float>.stride)
            let rangeCapacity = max(256, ranges.count * MemoryLayout<UInt32>.stride)
            guard let vertices = makeBuffer(capacity: vertexCapacity, usage: WGPUBufferUsage_Storage),
                  let modes = makeBuffer(capacity: modeCapacity, usage: WGPUBufferUsage_Storage),
                  let instance = makeBuffer(capacity: instanceCapacity, usage: WGPUBufferUsage_Vertex),
                  let range = makeBuffer(capacity: rangeCapacity, usage: WGPUBufferUsage_Vertex),
                  let bindGroup = makeBindGroup(vertices: vertices, modes: modes,
                                                vertexSize: vertexCapacity, modeSize: modeCapacity) else { return nil }
            laserPreviewRecords.append(LaserPreviewGPURecord(vertices: vertices, vertexCapacity: vertexCapacity,
                modes: modes, modeCapacity: modeCapacity, instance: instance, instanceCapacity: instanceCapacity,
                ranges: range, rangeCapacity: rangeCapacity, bindGroup: bindGroup))
        }
        var record = laserPreviewRecords[index]
        let vertexBytes = preview.vertices.count * MemoryLayout<Float>.stride
        let modeBytes = modeWords.count * MemoryLayout<UInt32>.stride
        let instanceBytes = instances.count * MemoryLayout<Float>.stride
        let rangeBytes = ranges.count * MemoryLayout<UInt32>.stride
        var replacements: [WGPUBuffer] = []
        var newVertices: WGPUBuffer?
        var newModes: WGPUBuffer?
        var newInstances: WGPUBuffer?
        var newRanges: WGPUBuffer?
        if vertexBytes > record.vertexCapacity {
            let next = max(vertexBytes, record.vertexCapacity * 2)
            guard let buffer = makeBuffer(capacity: next, usage: WGPUBufferUsage_Storage) else { return nil }
            replacements.append(buffer); newVertices = buffer; record.vertexCapacity = next
        }
        if modeBytes > record.modeCapacity {
            let next = max(modeBytes, record.modeCapacity * 2)
            guard let buffer = makeBuffer(capacity: next, usage: WGPUBufferUsage_Storage) else {
                replacements.forEach { wgpuBufferRelease($0) }; return nil
            }
            replacements.append(buffer); newModes = buffer; record.modeCapacity = next
        }
        if instanceBytes > record.instanceCapacity {
            let next = max(instanceBytes, record.instanceCapacity * 2)
            guard let buffer = makeBuffer(capacity: next, usage: WGPUBufferUsage_Vertex) else {
                replacements.forEach { wgpuBufferRelease($0) }; return nil
            }
            replacements.append(buffer); newInstances = buffer; record.instanceCapacity = next
        }
        if rangeBytes > record.rangeCapacity {
            let next = max(rangeBytes, record.rangeCapacity * 2)
            guard let buffer = makeBuffer(capacity: next, usage: WGPUBufferUsage_Vertex) else {
                replacements.forEach { wgpuBufferRelease($0) }; return nil
            }
            replacements.append(buffer); newRanges = buffer; record.rangeCapacity = next
        }
        let storageChanged = newVertices != nil || newModes != nil
        let candidateVertices = newVertices ?? record.vertices
        let candidateModes = newModes ?? record.modes
        let replacementGroup: WGPUBindGroup?
        if storageChanged {
            guard let bindGroup = makeBindGroup(vertices: candidateVertices, modes: candidateModes,
                                                vertexSize: record.vertexCapacity, modeSize: record.modeCapacity) else {
                replacements.forEach { wgpuBufferRelease($0) }; return nil
            }
            replacementGroup = bindGroup
        } else {
            replacementGroup = nil
        }
        if let newVertices { wgpuBufferRelease(record.vertices); record.vertices = newVertices; record.heldVertices = [] }
        if let newModes { wgpuBufferRelease(record.modes); record.modes = newModes; record.heldModes = [] }
        if let newInstances { wgpuBufferRelease(record.instance); record.instance = newInstances; record.heldInstances = [] }
        if let newRanges { wgpuBufferRelease(record.ranges); record.ranges = newRanges; record.heldRanges = [] }
        if let replacementGroup {
            wgpuBindGroupRelease(record.bindGroup); record.bindGroup = replacementGroup
        }
        if !Self.sameBytes(record.heldVertices, preview.vertices) { write(preview.vertices, to: record.vertices); record.heldVertices = preview.vertices }
        if !Self.sameBytes(record.heldModes, modeWords) { write(modeWords, to: record.modes); record.heldModes = modeWords }
        if !Self.sameBytes(record.heldInstances, instances) { write(instances, to: record.instance); record.heldInstances = instances }
        if !Self.sameBytes(record.heldRanges, ranges) { write(ranges, to: record.ranges); record.heldRanges = ranges }
        laserPreviewRecords[index] = record
        return record
    }

    private func ensureLaserPreviewBindGroupLayout() -> WGPUBindGroupLayout? {
        if let laserPreviewBindGroupLayout { return laserPreviewBindGroupLayout }
        var entries = [WGPUBindGroupLayoutEntry(), WGPUBindGroupLayoutEntry()]
        for index in 0..<2 {
            entries[index].binding = UInt32(index)
            entries[index].visibility = WGPUShaderStage_Vertex
            entries[index].buffer.type = WGPUBufferBindingType_ReadOnlyStorage
        }
        let layout = entries.withUnsafeBufferPointer { pointer -> WGPUBindGroupLayout? in
            var descriptor = WGPUBindGroupLayoutDescriptor()
            descriptor.entryCount = pointer.count
            descriptor.entries = pointer.baseAddress
            return wgpuDeviceCreateBindGroupLayout(device, &descriptor)
        }
        laserPreviewBindGroupLayout = layout
        return layout
    }

    private func ensureLaserPreviewPipeline() -> Bool {
        if laserPreviewPipeline != nil { return true }
        guard let bindGroupLayout = ensureLaserPreviewBindGroupLayout(),
              let shader = Self.makeShaderModule(device: device, wgsl: laserPreviewShaderSource) else { return false }
        let bindGroupLayouts: [WGPUBindGroupLayout?] = [bindGroupLayout]
        let pipelineLayout = bindGroupLayouts.withUnsafeBufferPointer { pointer -> WGPUPipelineLayout? in
            var descriptor = WGPUPipelineLayoutDescriptor()
            descriptor.bindGroupLayoutCount = pointer.count
            descriptor.bindGroupLayouts = pointer.baseAddress
            return wgpuDeviceCreatePipelineLayout(device, &descriptor)
        }
        guard let pipelineLayout else { wgpuShaderModuleRelease(shader); return false }
        laserPreviewShader = shader
        laserPreviewPipelineLayout = pipelineLayout
        wgpuDevicePushErrorScope(device, WGPUErrorFilter_Validation)
        let pipeline = Self.makeLaserPreviewPipeline(device: device, shader: shader,
            layout: pipelineLayout, format: surfaceFormat)
        let scope = PipelineScopeResult()
        var callback = WGPUPopErrorScopeCallbackInfo()
        callback.mode = WGPUCallbackMode_AllowProcessEvents
        callback.callback = { _, type, message, userdata1, _ in
            let result = Unmanaged<PipelineScopeResult>.fromOpaque(userdata1!).takeUnretainedValue()
            if type != WGPUErrorType_NoError, let data = message.data, message.length > 0 {
                result.message = String(decoding: UnsafeRawBufferPointer(start: data, count: message.length), as: UTF8.self)
            }
            result.done = true
        }
        callback.userdata1 = Unmanaged.passUnretained(scope).toOpaque()
        _ = wgpuDevicePopErrorScope(device, callback)
        while !scope.done { _ = wgpuDevicePoll(device, 1, nil) }
        if !scope.message.isEmpty { rendererLog("[LaserPreview] pipeline validation: \(scope.message)") }
        guard let pipeline else {
            wgpuShaderModuleRelease(shader)
            wgpuPipelineLayoutRelease(pipelineLayout)
            laserPreviewShader = nil
            laserPreviewPipelineLayout = nil
            return false
        }
        laserPreviewPipeline = pipeline
        return true
    }

    private static func shaderKind(for key: ShaderKey) -> Float {
        switch key {
        case ShaderLibrary.cellGlowKey: return 1
        case ShaderLibrary.cellShineKey: return 2
        case ShaderLibrary.hitFlashKey: return 3
        case ShaderLibrary.glassKey: return 4
        case ShaderLibrary.vhsKey: return 5
        case ShaderLibrary.foilKey: return 6
        case ShaderLibrary.lenticularKey: return 7
        case ShaderLibrary.warpKey: return 8
        case ShaderLibrary.circleClipKey: return 9
        case ShaderLibrary.conditionKey: return 10
        default: return 0
        }
    }

    /// Sets the scissor for a pass drawing into an attachment of `size`. Metal asserts
    /// that the scissor lies inside the attachment, so the rect is always cut to the
    /// attachment's own size: the compiled frame was laid out for the size the window
    /// had then, which can be larger than the attachment while a resize settles.
    func applyScissor(_ pass: WGPURenderPassEncoder, _ rect: PixelRect?, in size: PassSize) {
        let (x, y, width, height) = size.clamp(rect)
        wgpuRenderPassEncoderSetScissorRect(pass, x, y, width, height)
    }

    /// Whether two arrays hold the same bytes: a plain memory compare, where `==` walks the elements one by one.
    private static func sameBytes<T>(_ a: [T], _ b: [T]) -> Bool {
        guard a.count == b.count else { return false }
        if a.isEmpty { return true }
        return a.withUnsafeBytes { x in b.withUnsafeBytes { y in memcmp(x.baseAddress!, y.baseAddress!, x.count) == 0 } }
    }

    private func upload(_ floats: [Float], into buffer: inout WGPUBuffer?, capacity: inout Int, held: inout [Float]) -> Int {
        let byteCount = floats.count * MemoryLayout<Float>.stride
        guard byteCount > 0 else { return 0 }
        if byteCount > capacity {
            held = []
            if let buffer { wgpuBufferRelease(buffer) }
            capacity = max(byteCount, max(65_536, capacity * 2))
            var descriptor = WGPUBufferDescriptor()
            descriptor.usage = WGPUBufferUsage_Vertex | WGPUBufferUsage_CopyDst
            descriptor.size = UInt64(capacity)
            buffer = wgpuDeviceCreateBuffer(device, &descriptor)
        }
        if let buffer, !Self.sameBytes(held, floats) {
            floats.withUnsafeBytes { wgpuQueueWriteBuffer(queue, buffer, 0, $0.baseAddress, $0.count) }
            held = floats
        }
        return byteCount
    }

    /// Builds the sprite shader, sampler, bind-group layout and pipeline on
    /// first use. Returns false (and leaves the sprite path disabled) on failure.
    private func ensureSpriteResources() -> Bool {
        if spritePipeline != nil { return true }

        var samplerDescriptor = WGPUSamplerDescriptor()
        samplerDescriptor.addressModeU = WGPUAddressMode_ClampToEdge
        samplerDescriptor.addressModeV = WGPUAddressMode_ClampToEdge
        samplerDescriptor.addressModeW = WGPUAddressMode_ClampToEdge
        samplerDescriptor.magFilter = WGPUFilterMode_Linear
        samplerDescriptor.minFilter = WGPUFilterMode_Linear
        samplerDescriptor.mipmapFilter = WGPUMipmapFilterMode_Linear
        samplerDescriptor.lodMaxClamp = 32
        samplerDescriptor.maxAnisotropy = 1
        guard let sampler = wgpuDeviceCreateSampler(device, &samplerDescriptor) else { return false }

        var layoutEntries = [WGPUBindGroupLayoutEntry(), WGPUBindGroupLayoutEntry()]
        layoutEntries[0].binding = 0
        layoutEntries[0].visibility = WGPUShaderStage_Fragment
        layoutEntries[0].texture.sampleType = WGPUTextureSampleType_Float
        layoutEntries[0].texture.viewDimension = WGPUTextureViewDimension_2D
        layoutEntries[1].binding = 1
        layoutEntries[1].visibility = WGPUShaderStage_Fragment
        layoutEntries[1].sampler.type = WGPUSamplerBindingType_Filtering
        let bindGroupLayout = layoutEntries.withUnsafeBufferPointer { pointer -> WGPUBindGroupLayout? in
            var descriptor = WGPUBindGroupLayoutDescriptor()
            descriptor.entryCount = pointer.count
            descriptor.entries = pointer.baseAddress
            return wgpuDeviceCreateBindGroupLayout(device, &descriptor)
        }
        guard let bindGroupLayout else {
            wgpuSamplerRelease(sampler); return false
        }

        let layouts: [WGPUBindGroupLayout?] = [bindGroupLayout]
        let pipelineLayout: WGPUPipelineLayout? = layouts.withUnsafeBufferPointer { pointer in
            var descriptor = WGPUPipelineLayoutDescriptor()
            descriptor.bindGroupLayoutCount = pointer.count
            descriptor.bindGroupLayouts = pointer.baseAddress
            return wgpuDeviceCreatePipelineLayout(device, &descriptor)
        }
        guard let pipelineLayout,
              let shaderModule = Self.makeShaderModule(device: device, wgsl: spriteWGSL),
              let pipeline = Self.makeSpritePipeline(
                device: device, shader: shaderModule, layout: pipelineLayout, format: surfaceFormat
              ),
              let fontModule = Self.makeShaderModule(device: device, wgsl: fontWGSL),
              let fontPipeline = Self.makeFontPipeline(
                device: device, shader: fontModule, layout: pipelineLayout, format: surfaceFormat
              ) else {
            wgpuBindGroupLayoutRelease(bindGroupLayout); wgpuSamplerRelease(sampler)
            return false
        }
        wgpuPipelineLayoutRelease(pipelineLayout)

        spriteSampler = sampler
        spriteBindGroupLayout = bindGroupLayout
        spriteShader = shaderModule
        spritePipeline = pipeline
        fontShader = fontModule
        self.fontPipeline = fontPipeline
        return true
    }

    /// Builds the offscreen scene texture (re-created on resize), the post
    /// sampler/uniform/pipeline, and the bind group. False disables the pass.
    private func ensurePostResources() -> Bool {
        if sceneTexture == nil || sceneTextureWidth != configuredWidth || sceneTextureHeight != configuredHeight {
            if let sceneView { wgpuTextureViewRelease(sceneView) }
            if let sceneTexture { wgpuTextureRelease(sceneTexture) }
            if let postBindGroup { wgpuBindGroupRelease(postBindGroup); self.postBindGroup = nil }
            sceneView = nil; sceneTexture = nil

            var descriptor = WGPUTextureDescriptor()
            descriptor.usage = WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding
            descriptor.dimension = WGPUTextureDimension_2D
            descriptor.size = WGPUExtent3D(width: configuredWidth, height: configuredHeight, depthOrArrayLayers: 1)
            descriptor.format = surfaceFormat
            descriptor.mipLevelCount = 1
            descriptor.sampleCount = 1
            guard let tex = wgpuDeviceCreateTexture(device, &descriptor),
                  let view = wgpuTextureCreateView(tex, nil) else { return false }
            sceneTexture = tex
            sceneView = view
            sceneTextureWidth = configuredWidth
            sceneTextureHeight = configuredHeight
        }

        if postPipeline == nil {
            var samplerDescriptor = WGPUSamplerDescriptor()
            samplerDescriptor.addressModeU = WGPUAddressMode_ClampToEdge
            samplerDescriptor.addressModeV = WGPUAddressMode_ClampToEdge
            samplerDescriptor.addressModeW = WGPUAddressMode_ClampToEdge
            samplerDescriptor.magFilter = WGPUFilterMode_Linear
            samplerDescriptor.minFilter = WGPUFilterMode_Linear
            samplerDescriptor.mipmapFilter = WGPUMipmapFilterMode_Nearest
            samplerDescriptor.lodMaxClamp = 32
            samplerDescriptor.maxAnisotropy = 1
            guard let sampler = wgpuDeviceCreateSampler(device, &samplerDescriptor) else { return false }

            var bufferDescriptor = WGPUBufferDescriptor()
            bufferDescriptor.usage = WGPUBufferUsage_Uniform | WGPUBufferUsage_CopyDst
            bufferDescriptor.size = UInt64(Self.postUniformFloatCount * MemoryLayout<Float>.stride)
            guard let uniform = wgpuDeviceCreateBuffer(device, &bufferDescriptor) else {
                wgpuSamplerRelease(sampler); return false
            }

            var layoutEntries = [WGPUBindGroupLayoutEntry(), WGPUBindGroupLayoutEntry(), WGPUBindGroupLayoutEntry(), WGPUBindGroupLayoutEntry()]
            layoutEntries[0].binding = 0
            layoutEntries[0].visibility = WGPUShaderStage_Fragment
            layoutEntries[0].texture.sampleType = WGPUTextureSampleType_Float
            layoutEntries[0].texture.viewDimension = WGPUTextureViewDimension_2D
            layoutEntries[1].binding = 1
            layoutEntries[1].visibility = WGPUShaderStage_Fragment
            layoutEntries[1].sampler.type = WGPUSamplerBindingType_Filtering
            layoutEntries[2].binding = 2
            layoutEntries[2].visibility = WGPUShaderStage_Fragment
            layoutEntries[2].buffer.type = WGPUBufferBindingType_Uniform
            layoutEntries[3].binding = 3
            layoutEntries[3].visibility = WGPUShaderStage_Fragment
            layoutEntries[3].texture.sampleType = WGPUTextureSampleType_Depth
            layoutEntries[3].texture.viewDimension = WGPUTextureViewDimension_2D
            let bindGroupLayout = layoutEntries.withUnsafeBufferPointer { pointer -> WGPUBindGroupLayout? in
                var descriptor = WGPUBindGroupLayoutDescriptor()
                descriptor.entryCount = pointer.count
                descriptor.entries = pointer.baseAddress
                return wgpuDeviceCreateBindGroupLayout(device, &descriptor)
            }
            guard let bindGroupLayout else { wgpuSamplerRelease(sampler); wgpuBufferRelease(uniform); return false }

            let layouts: [WGPUBindGroupLayout?] = [bindGroupLayout]
            let pipelineLayout: WGPUPipelineLayout? = layouts.withUnsafeBufferPointer { pointer in
                var descriptor = WGPUPipelineLayoutDescriptor()
                descriptor.bindGroupLayoutCount = pointer.count
                descriptor.bindGroupLayouts = pointer.baseAddress
                return wgpuDeviceCreatePipelineLayout(device, &descriptor)
            }
            guard let pipelineLayout,
                  let shaderModule = Self.makeShaderModule(device: device, wgsl: postWGSL),
                  let pipeline = Self.makePostPipeline(device: device, shader: shaderModule,
                                                      layout: pipelineLayout, format: surfaceFormat) else {
                wgpuBindGroupLayoutRelease(bindGroupLayout); wgpuSamplerRelease(sampler); wgpuBufferRelease(uniform)
                return false
            }
            wgpuPipelineLayoutRelease(pipelineLayout)
            postSampler = sampler
            postUniformBuffer = uniform
            postBindGroupLayout = bindGroupLayout
            postShader = shaderModule
            postPipeline = pipeline
        }

        if postBindGroup == nil, let sceneView, let postSampler, let postUniformBuffer, let postBindGroupLayout {
            postBindGroup = makePostBindGroup(layout: postBindGroupLayout, source: sceneView,
                                              sampler: postSampler, uniform: postUniformBuffer)
        }
        return postPipeline != nil && postBindGroup != nil
    }

    static func makeShaderModule(device: WGPUDevice, wgsl: String) -> WGPUShaderModule? {
        withWGPUString(wgsl) { code in
            var source = WGPUShaderSourceWGSL()
            source.chain.sType = WGPUSType_ShaderSourceWGSL
            source.code = code
            return withChained(&source) { chain in
                var descriptor = WGPUShaderModuleDescriptor()
                descriptor.nextInChain = chain
                return wgpuDeviceCreateShaderModule(device, &descriptor)
            }
        }
    }

    private static func makePipeline(
        device: WGPUDevice,
        shader: WGPUShaderModule,
        format: WGPUTextureFormat,
        topology: WGPUPrimitiveTopology = WGPUPrimitiveTopology_TriangleList
    ) -> WGPURenderPipeline? {
        withWGPUString("vs_main") { vertexEntry in
            withWGPUString("fs_main") { fragmentEntry in
                var attributes = [WGPUVertexAttribute(), WGPUVertexAttribute()]
                attributes[0].format = WGPUVertexFormat_Float32x2
                attributes[0].offset = 0
                attributes[0].shaderLocation = 0
                attributes[1].format = WGPUVertexFormat_Float32x4
                attributes[1].offset = 2 * UInt64(MemoryLayout<Float>.stride)
                attributes[1].shaderLocation = 1

                return attributes.withUnsafeBufferPointer { attributePointer in
                    var bufferLayout = WGPUVertexBufferLayout()
                    bufferLayout.stepMode = WGPUVertexStepMode_Vertex
                    bufferLayout.arrayStride = 6 * UInt64(MemoryLayout<Float>.stride)
                    bufferLayout.attributeCount = attributes.count
                    bufferLayout.attributes = attributePointer.baseAddress

                    return withUnsafePointer(to: &bufferLayout) { bufferPointer in
                        var blend = WGPUBlendState()
                        blend.color.operation = WGPUBlendOperation_Add
                        blend.color.srcFactor = WGPUBlendFactor_SrcAlpha
                        blend.color.dstFactor = WGPUBlendFactor_OneMinusSrcAlpha
                        blend.alpha.operation = WGPUBlendOperation_Add
                        blend.alpha.srcFactor = WGPUBlendFactor_One
                        blend.alpha.dstFactor = WGPUBlendFactor_OneMinusSrcAlpha

                        return withUnsafePointer(to: &blend) { blendPointer in
                            var target = WGPUColorTargetState()
                            target.format = format
                            target.blend = blendPointer
                            target.writeMask = WGPUColorWriteMask_All

                            return withUnsafePointer(to: &target) { targetPointer in
                                var fragment = WGPUFragmentState()
                                fragment.module = shader
                                fragment.entryPoint = fragmentEntry
                                fragment.targetCount = 1
                                fragment.targets = targetPointer

                                return withUnsafePointer(to: &fragment) { fragmentPointer in
                                    var descriptor = WGPURenderPipelineDescriptor()
                                    descriptor.vertex.module = shader
                                    descriptor.vertex.entryPoint = vertexEntry
                                    descriptor.vertex.bufferCount = 1
                                    descriptor.vertex.buffers = bufferPointer
                                    descriptor.primitive.topology = topology
                                    descriptor.primitive.frontFace = WGPUFrontFace_CCW
                                    descriptor.primitive.cullMode = WGPUCullMode_None
                                    descriptor.multisample.count = 1
                                    descriptor.multisample.mask = UInt32.max
                                    descriptor.fragment = fragmentPointer
                                    return wgpuDeviceCreateRenderPipeline(device, &descriptor)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private static func makeLaserPreviewPipeline(device: WGPUDevice, shader: WGPUShaderModule,
                                                 layout: WGPUPipelineLayout,
                                                 format: WGPUTextureFormat) -> WGPURenderPipeline? {
        withWGPUString("vs_main") { vertexEntry in
            withWGPUString("fs_main") { fragmentEntry in
                var instanceAttributes = (0..<7).map { _ in WGPUVertexAttribute() }
                for i in 0..<4 {
                    instanceAttributes[i].format = WGPUVertexFormat_Float32x4
                    instanceAttributes[i].offset = UInt64(i * 16)
                    instanceAttributes[i].shaderLocation = UInt32(i)
                }
                instanceAttributes[4].format = WGPUVertexFormat_Float32x4
                instanceAttributes[4].offset = 64
                instanceAttributes[4].shaderLocation = 4
                instanceAttributes[5].format = WGPUVertexFormat_Float32x4
                instanceAttributes[5].offset = 80
                instanceAttributes[5].shaderLocation = 5
                instanceAttributes[6].format = WGPUVertexFormat_Float32x4
                instanceAttributes[6].offset = 96
                instanceAttributes[6].shaderLocation = 7
                var rangeAttribute = WGPUVertexAttribute()
                rangeAttribute.format = WGPUVertexFormat_Uint32x2
                rangeAttribute.offset = 0
                rangeAttribute.shaderLocation = 6
                return instanceAttributes.withUnsafeBufferPointer { instanceAttrs in
                    withUnsafePointer(to: &rangeAttribute) { rangeAttr in
                        var layouts = [WGPUVertexBufferLayout(), WGPUVertexBufferLayout()]
                        layouts[0].stepMode = WGPUVertexStepMode_Instance
                        layouts[0].arrayStride = 112
                        layouts[0].attributeCount = instanceAttrs.count
                        layouts[0].attributes = instanceAttrs.baseAddress
                        layouts[1].stepMode = WGPUVertexStepMode_Instance
                        layouts[1].arrayStride = 8
                        layouts[1].attributeCount = 1
                        layouts[1].attributes = rangeAttr
                        return layouts.withUnsafeBufferPointer { layoutPointer in
                            var blend = WGPUBlendState()
                            blend.color.operation = WGPUBlendOperation_Add
                            blend.color.srcFactor = WGPUBlendFactor_One
                            blend.color.dstFactor = WGPUBlendFactor_OneMinusSrcAlpha
                            blend.alpha.operation = WGPUBlendOperation_Add
                            blend.alpha.srcFactor = WGPUBlendFactor_One
                            blend.alpha.dstFactor = WGPUBlendFactor_OneMinusSrcAlpha
                            return withUnsafePointer(to: &blend) { blendPointer in
                                var target = WGPUColorTargetState()
                                target.format = format
                                target.blend = blendPointer
                                target.writeMask = WGPUColorWriteMask_All
                                return withUnsafePointer(to: &target) { targetPointer in
                                    var fragment = WGPUFragmentState()
                                    fragment.module = shader
                                    fragment.entryPoint = fragmentEntry
                                    fragment.targetCount = 1
                                    fragment.targets = targetPointer
                                    return withUnsafePointer(to: &fragment) { fragmentPointer in
                                        var descriptor = WGPURenderPipelineDescriptor()
                                        descriptor.layout = layout
                                        descriptor.vertex.module = shader
                                        descriptor.vertex.entryPoint = vertexEntry
                                        descriptor.vertex.bufferCount = layoutPointer.count
                                        descriptor.vertex.buffers = layoutPointer.baseAddress
                                        descriptor.primitive.topology = WGPUPrimitiveTopology_LineList
                                        descriptor.primitive.frontFace = WGPUFrontFace_CCW
                                        descriptor.primitive.cullMode = WGPUCullMode_None
                                        descriptor.multisample.count = 1
                                        descriptor.multisample.mask = UInt32.max
                                        descriptor.fragment = fragmentPointer
                                        return wgpuDeviceCreateRenderPipeline(device, &descriptor)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Sprite pipeline: vertex `pos(2) + uv(2) + tint(4)` stride 32, premultiplied
    /// alpha blend, explicit layout carrying the texture+sampler bind group.
    private static func makeSpritePipeline(
        device: WGPUDevice,
        shader: WGPUShaderModule,
        layout: WGPUPipelineLayout,
        format: WGPUTextureFormat
    ) -> WGPURenderPipeline? {
        withWGPUString("vs_main") { vertexEntry in
            withWGPUString("fs_main") { fragmentEntry in
                let floatStride = UInt64(MemoryLayout<Float>.stride)
                var attributes = [WGPUVertexAttribute(), WGPUVertexAttribute(), WGPUVertexAttribute()]
                attributes[0].format = WGPUVertexFormat_Float32x2
                attributes[0].offset = 0
                attributes[0].shaderLocation = 0
                attributes[1].format = WGPUVertexFormat_Float32x2
                attributes[1].offset = 2 * floatStride
                attributes[1].shaderLocation = 1
                attributes[2].format = WGPUVertexFormat_Float32x4
                attributes[2].offset = 4 * floatStride
                attributes[2].shaderLocation = 2

                return attributes.withUnsafeBufferPointer { attributePointer in
                    var bufferLayout = WGPUVertexBufferLayout()
                    bufferLayout.stepMode = WGPUVertexStepMode_Vertex
                    bufferLayout.arrayStride = 8 * floatStride
                    bufferLayout.attributeCount = attributes.count
                    bufferLayout.attributes = attributePointer.baseAddress

                    return withUnsafePointer(to: &bufferLayout) { bufferPointer in
                        var blend = WGPUBlendState()
                        blend.color.operation = WGPUBlendOperation_Add
                        blend.color.srcFactor = WGPUBlendFactor_One
                        blend.color.dstFactor = WGPUBlendFactor_OneMinusSrcAlpha
                        blend.alpha.operation = WGPUBlendOperation_Add
                        blend.alpha.srcFactor = WGPUBlendFactor_One
                        blend.alpha.dstFactor = WGPUBlendFactor_OneMinusSrcAlpha

                        return withUnsafePointer(to: &blend) { blendPointer in
                            var target = WGPUColorTargetState()
                            target.format = format
                            target.blend = blendPointer
                            target.writeMask = WGPUColorWriteMask_All

                            return withUnsafePointer(to: &target) { targetPointer in
                                var fragment = WGPUFragmentState()
                                fragment.module = shader
                                fragment.entryPoint = fragmentEntry
                                fragment.targetCount = 1
                                fragment.targets = targetPointer

                                return withUnsafePointer(to: &fragment) { fragmentPointer in
                                    var descriptor = WGPURenderPipelineDescriptor()
                                    descriptor.layout = layout
                                    descriptor.vertex.module = shader
                                    descriptor.vertex.entryPoint = vertexEntry
                                    descriptor.vertex.bufferCount = 1
                                    descriptor.vertex.buffers = bufferPointer
                                    descriptor.primitive.topology = WGPUPrimitiveTopology_TriangleList
                                    descriptor.primitive.frontFace = WGPUFrontFace_CCW
                                    descriptor.primitive.cullMode = WGPUCullMode_None
                                    descriptor.multisample.count = 1
                                    descriptor.multisample.mask = UInt32.max
                                    descriptor.fragment = fragmentPointer
                                    return wgpuDeviceCreateRenderPipeline(device, &descriptor)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Font pipeline: one SDF quad pass draws both the outline and fill. Its
    /// vertices carry two premultiplied colors plus the outline width in atlas
    /// pixels; ordinary sprites stay on the lighter eight-float pipeline.
    private static func makeFontPipeline(
        device: WGPUDevice,
        shader: WGPUShaderModule,
        layout: WGPUPipelineLayout,
        format: WGPUTextureFormat
    ) -> WGPURenderPipeline? {
        withWGPUString("vs_main") { vertexEntry in
            withWGPUString("fs_main") { fragmentEntry in
                let floatStride = UInt64(MemoryLayout<Float>.stride)
                var attributes = [WGPUVertexAttribute(), WGPUVertexAttribute(), WGPUVertexAttribute(),
                                  WGPUVertexAttribute(), WGPUVertexAttribute(), WGPUVertexAttribute()]
                attributes[0].format = WGPUVertexFormat_Float32x2
                attributes[0].offset = 0
                attributes[0].shaderLocation = 0
                attributes[1].format = WGPUVertexFormat_Float32x2
                attributes[1].offset = 2 * floatStride
                attributes[1].shaderLocation = 1
                attributes[2].format = WGPUVertexFormat_Float32x4
                attributes[2].offset = 4 * floatStride
                attributes[2].shaderLocation = 2
                attributes[3].format = WGPUVertexFormat_Float32x4
                attributes[3].offset = 8 * floatStride
                attributes[3].shaderLocation = 3
                attributes[4].format = WGPUVertexFormat_Float32
                attributes[4].offset = 12 * floatStride
                attributes[4].shaderLocation = 4
                attributes[5].format = WGPUVertexFormat_Float32
                attributes[5].offset = 13 * floatStride
                attributes[5].shaderLocation = 5

                return attributes.withUnsafeBufferPointer { attributePointer in
                    var bufferLayout = WGPUVertexBufferLayout()
                    bufferLayout.stepMode = WGPUVertexStepMode_Vertex
                    bufferLayout.arrayStride = 14 * floatStride
                    bufferLayout.attributeCount = attributes.count
                    bufferLayout.attributes = attributePointer.baseAddress

                    return withUnsafePointer(to: &bufferLayout) { bufferPointer in
                        var blend = WGPUBlendState()
                        blend.color.operation = WGPUBlendOperation_Add
                        blend.color.srcFactor = WGPUBlendFactor_One
                        blend.color.dstFactor = WGPUBlendFactor_OneMinusSrcAlpha
                        blend.alpha.operation = WGPUBlendOperation_Add
                        blend.alpha.srcFactor = WGPUBlendFactor_One
                        blend.alpha.dstFactor = WGPUBlendFactor_OneMinusSrcAlpha
                        return withUnsafePointer(to: &blend) { blendPointer in
                            var target = WGPUColorTargetState()
                            target.format = format
                            target.blend = blendPointer
                            target.writeMask = WGPUColorWriteMask_All
                            return withUnsafePointer(to: &target) { targetPointer in
                                var fragment = WGPUFragmentState()
                                fragment.module = shader
                                fragment.entryPoint = fragmentEntry
                                fragment.targetCount = 1
                                fragment.targets = targetPointer
                                return withUnsafePointer(to: &fragment) { fragmentPointer in
                                    var descriptor = WGPURenderPipelineDescriptor()
                                    descriptor.layout = layout
                                    descriptor.vertex.module = shader
                                    descriptor.vertex.entryPoint = vertexEntry
                                    descriptor.vertex.bufferCount = 1
                                    descriptor.vertex.buffers = bufferPointer
                                    descriptor.primitive.topology = WGPUPrimitiveTopology_TriangleList
                                    descriptor.primitive.frontFace = WGPUFrontFace_CCW
                                    descriptor.primitive.cullMode = WGPUCullMode_None
                                    descriptor.multisample.count = 1
                                    descriptor.multisample.mask = UInt32.max
                                    descriptor.fragment = fragmentPointer
                                    return wgpuDeviceCreateRenderPipeline(device, &descriptor)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Post pipeline: no vertex buffers (a 3-vertex fullscreen triangle from
    /// `@builtin(vertex_index)`). It supports alpha blending so the same pass
    /// can composite an isolated view layer over its parent.
    private static func makePostPipeline(
        device: WGPUDevice, shader: WGPUShaderModule, layout: WGPUPipelineLayout, format: WGPUTextureFormat
    ) -> WGPURenderPipeline? {
        withWGPUString("vs_main") { vertexEntry in
            withWGPUString("fs_main") { fragmentEntry in
                var target = WGPUColorTargetState()
                target.format = format
                var blend = WGPUBlendState()
                blend.color.operation = WGPUBlendOperation_Add
                blend.color.srcFactor = WGPUBlendFactor_One
                blend.color.dstFactor = WGPUBlendFactor_OneMinusSrcAlpha
                blend.alpha.operation = WGPUBlendOperation_Add
                blend.alpha.srcFactor = WGPUBlendFactor_One
                blend.alpha.dstFactor = WGPUBlendFactor_OneMinusSrcAlpha
                return withUnsafePointer(to: &blend) { blendPointer in
                    target.blend = blendPointer
                    target.writeMask = WGPUColorWriteMask_All
                    return withUnsafePointer(to: &target) { targetPointer in
                        var fragment = WGPUFragmentState()
                        fragment.module = shader
                        fragment.entryPoint = fragmentEntry
                        fragment.targetCount = 1
                        fragment.targets = targetPointer
                        return withUnsafePointer(to: &fragment) { fragmentPointer in
                            var descriptor = WGPURenderPipelineDescriptor()
                            descriptor.layout = layout
                            descriptor.vertex.module = shader
                            descriptor.vertex.entryPoint = vertexEntry
                            descriptor.vertex.bufferCount = 0
                            descriptor.primitive.topology = WGPUPrimitiveTopology_TriangleList
                            descriptor.primitive.frontFace = WGPUFrontFace_CCW
                            descriptor.primitive.cullMode = WGPUCullMode_None
                            descriptor.multisample.count = 1
                            descriptor.multisample.mask = UInt32.max
                            descriptor.fragment = fragmentPointer
                            return wgpuDeviceCreateRenderPipeline(device, &descriptor)
                        }
                    }
                }
            }
        }
    }
}
