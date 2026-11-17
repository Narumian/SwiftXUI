/// Backend boundary for one compiled frame.
///
/// `XRender` owns the renderer-neutral frame model; platform packages provide
/// the concrete implementation that uploads it to Metal, WebGPU, or another
/// graphics API.
public protocol XRenderer: AnyObject {
    func render(_ frame: CompiledFrame, time: Float)
}

/// A texture that something other than the renderer drew, on the renderer's own GPU (a worker's render target). The
/// concrete kind is the backend's; a renderer that does not know a kind ignores it.
public protocol XExternalTexture: AnyObject, Sendable {}

/// Optional texture capability used by dynamic fonts and other image assets.
public protocol XTextureRenderer: XRenderer {
    func registerTexture(_ id: TextureID, rgba: [UInt8], width: Int, height: Int)
    func updateTexture(_ id: TextureID, rgba: [UInt8], y: Int, width: Int, height: Int)
    /// Makes `id` name `texture`, without copying it: the picture stays on the GPU where its worker drew it.
    func adoptExternalTexture(_ id: TextureID, _ texture: any XExternalTexture)
}

extension XTextureRenderer {
    public func adoptExternalTexture(_ id: TextureID, _ texture: any XExternalTexture) {}
}
