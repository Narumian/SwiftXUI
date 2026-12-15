import Foundation
import XRender
import XUI

/// The textures of `PixelPreview`s: one for each key, made when the first picture of a key is drawn and rewritten when a
/// newer one is. The renderer is not reachable from a canvas, so the uploads wait here until the session hands them over
/// (`XAppSession.takeFontTextureUpdates`), before the frame that draws them is submitted.
final class DynamicTextureRegistry: @unchecked Sendable {
    static let shared = DynamicTextureRegistry()

    private struct Entry { var id: TextureID; var revision: Int; var width: Int; var height: Int }
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var pending: [XUIFontTextureUpdate] = []
    /// Far from the ids the glyph atlases and loaded images take.
    private var next: UInt32 = 0x7000_0000

    func texture(for frame: PixelFrame) -> TextureID? {
        guard frame.width > 0, frame.height > 0, frame.rgba.count >= frame.width * frame.height * 4 else { return nil }
        return lock.withLock {
            var entry = entries[frame.key]
            if let current = entry, current.revision == frame.revision, current.width == frame.width, current.height == frame.height {
                return current.id
            }
            if let current = entry, current.width == frame.width, current.height == frame.height {
                pending.append(.update(id: current.id, rgba: frame.rgba, y: 0, width: frame.width, height: frame.height))
                entry = Entry(id: current.id, revision: frame.revision, width: frame.width, height: frame.height)
            } else {
                let id = entry?.id ?? { defer { next += 1 }; return TextureID(next) }()
                pending.append(.create(id: id, rgba: frame.rgba, width: frame.width, height: frame.height))
                entry = Entry(id: id, revision: frame.revision, width: frame.width, height: frame.height)
            }
            entries[frame.key] = entry
            return entry!.id
        }
    }

    private struct ExternalEntry { var id: TextureID; var texture: any XExternalTexture; var revision: Int }
    /// The textures drawn anew in place since the last `takeRefreshed`: nothing was uploaded, but what shows them changed.
    private var refreshed: Set<TextureID> = []
    private var externals: [String: ExternalEntry] = [:]

    /// The id that names `frame`'s texture; the first time a slot shows a texture (or a new one) it is handed to the renderer.
    func texture(for frame: GPUTextureFrame) -> TextureID {
        lock.withLock {
            let name = "\(frame.key)#\(frame.slot)"
            if let known = externals[name], known.texture === frame.texture {
                if known.revision != frame.revision { refreshed.insert(known.id); externals[name]?.revision = frame.revision }
                return known.id
            }
            let id = externals[name]?.id ?? { defer { next += 1 }; return TextureID(next) }()
            externals[name] = ExternalEntry(id: id, texture: frame.texture, revision: frame.revision)
            pending.append(.adopt(id: id, texture: frame.texture))
            return id
        }
    }

    func takeRefreshed() -> Set<TextureID> {
        lock.withLock {
            defer { refreshed.removeAll(keepingCapacity: true) }
            return refreshed
        }
    }
    func takePending() -> [XUIFontTextureUpdate] {
        lock.withLock {
            let updates = pending
            pending.removeAll(keepingCapacity: true)
            return updates
        }
    }
}

extension SceneCanvas: XUI.PixelPreviewSink {
    public func drawPixels(_ frame: PixelFrame, in rect: XUI.Rect) {
        guard let texture = DynamicTextureRegistry.shared.texture(for: frame) else { return }
        builder.sprite(texture, in: rect.render, opacity: 1, layer: layer)
    }
}

extension SceneCanvas: XUI.GPUTexturePreviewSink {
    public func drawGPUTexture(_ frame: GPUTextureFrame, in rect: XUI.Rect) {
        builder.sprite(DynamicTextureRegistry.shared.texture(for: frame), in: rect.render, source: frame.part?.render, opacity: 1, layer: layer)
    }
}
