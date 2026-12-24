import Foundation
import XRender
import XUI

/// Configuration shared by an XApp and the host that presents it.
public struct XAppConfiguration {
    public var size: RenderSize
    public var background: RenderColor
    public var environment: EnvironmentValues
    public var mcpEnabled: Bool
    /// TrueType data by semantic role. Empty keeps the built-in vector fallback.
    public var fonts: [FontRole: Data]
    /// Ordered fallback faces used when the primary face lacks a character.
    public var fallbackFonts: [FontRole: [Data]]
    /// How the letters of a role are set: their spacing, and what a line is centred by.
    public var fontSettings: [FontRole: FontSetting]

    public init(
        size: RenderSize = RenderSize(width: 1920, height: 1080),
        background: RenderColor = RenderColor(0, 0, 0, 0),
        environment: EnvironmentValues = EnvironmentValues(),
        mcpEnabled: Bool = false,
        fonts: [FontRole: Data] = [:],
        fallbackFonts: [FontRole: [Data]] = [:],
        fontSettings: [FontRole: FontSetting] = [:]
    ) {
        self.size = size
        self.background = background
        self.environment = environment
        self.mcpEnabled = mcpEnabled
        self.fonts = fonts
        self.fallbackFonts = fallbackFonts
        self.fontSettings = fontSettings
    }
}

/// The declarative application root. Platform lifecycle and display-loop
/// integration are supplied by the host layer; the app only declares its root
/// XView and presentation configuration.
@XUIActor
public protocol XApp {
    associatedtype Body: XView
    associatedtype Delegate: XAppDelegate

    @XViewBuilder
    var body: Body { get }

    var delegate: Delegate { get }
    var configuration: XAppConfiguration { get }
}

@XUIActor
public extension XApp {
    var configuration: XAppConfiguration { XAppConfiguration() }
}

/// A live application session. It owns one XUIHost so declarative state stays
/// alive across frame renders instead of being recreated with every call.
@XUIActor
public final class XAppSession<App: XApp> {
    public let app: App
    public let host: XUIHost
    public private(set) var lastFrame: XUIFrame?
    private let dynamicFonts: DynamicFontBook?
    private var fontRevision: UInt64?
    private var fontSnapshot: FontBook?
    private var fontUploads: [XUIFontTextureUpdate] = []

    public init(_ app: App) {
        self.app = app
        let configuration = app.configuration
        self.host = XUIHost(
            size: configuration.size,
            background: configuration.background,
            environment: configuration.environment
        )
        let faces = configuration.fonts.compactMapValues { TrueTypeFont(data: $0) }
        let fallbacks = configuration.fallbackFonts.mapValues { $0.compactMap { TrueTypeFont(data: $0) } }
        self.dynamicFonts = faces.isEmpty ? nil : DynamicFontBook(fonts: faces, fallbackFonts: fallbacks, settings: configuration.fontSettings)
    }

    /// Pass a layout revision to retain the placed root while that revision
    /// stays stable. Advance it for external and reference-backed state changes
    /// read by the view tree. Use nil while declaration reads untracked live
    /// values. Time-dependent layout can call StateStore.requireLayoutNextFrame().
    /// Time-dependent paint can read the current render context or live data.
    @discardableResult
    public func render(time: Double? = nil, pixelScale: Float = 1, useFonts: Bool = true, layoutRevision: UInt64? = nil) async -> XUIFrame {
        if !useFonts { host.fonts = nil }
        else if dynamicFonts != nil { host.fonts = fontSnapshot }
        var frame = await host.render(time: time, layoutRevision: layoutRevision) { app.body }
        if let dynamicFonts, useFonts {
            // Resolve glyph metrics before the final layout, so hit targets and
            // line wrapping are measured with the same faces used to draw.
            dynamicFonts.prepare(frame.scene, pixelScale: pixelScale)
            if fontRevision != dynamicFonts.revision {
                fontSnapshot = dynamicFonts.snapshot()
                fontRevision = dynamicFonts.revision
                host.fonts = fontSnapshot
                let first = frame.stats
                frame = await host.render(time: time, layoutRevision: layoutRevision) { app.body }
                var stats = frame.stats
                stats.layoutPasses += first.layoutPasses
                stats.measureCalls += first.measureCalls
                stats.staticDrawHits += first.staticDrawHits
                stats.staticDrawMisses += first.staticDrawMisses
                frame = XUIFrame(scene: frame.scene, layout: frame.layout, stats: stats)
                dynamicFonts.prepare(frame.scene, pixelScale: pixelScale)
                if fontRevision != dynamicFonts.revision {
                    fontSnapshot = dynamicFonts.snapshot()
                    fontRevision = dynamicFonts.revision
                    host.fonts = fontSnapshot
                }
            }
            dynamicFonts.sync(register: { id, bytes, width, height in
                fontUploads.append(.create(id: id, rgba: bytes, width: width, height: height))
            }, update: { id, bytes, y, width, height in
                fontUploads.append(.update(id: id, rgba: bytes, y: y, width: width, height: height))
            })
        }
        lastFrame = frame
        return frame
    }

    /// Drain before submitting the corresponding compiled frame to the renderer.
    public func takeFontTextureUpdates() -> [XUIFontTextureUpdate] {
        let updates = fontUploads + DynamicTextureRegistry.shared.takePending()
        fontUploads.removeAll(keepingCapacity: true)
        return updates
    }

    /// What `after` changes of the screen from `before`, the scene drawn last, with `updates` (from
    /// `takeFontTextureUpdates`) giving textures new contents in between. Text is measured as this session's fonts draw it.
    public func change(from before: Scene?, to after: Scene, updates: [XUIFontTextureUpdate]) -> SceneChange {
        let fonts = host.fonts
        let refreshed = Set(updates.map(\.id)).union(DynamicTextureRegistry.shared.takeRefreshed())
        return SceneChange.between(before, after, refreshed: refreshed) { text in
            fonts?[text.font]?.width(text.string, textScale: text.scale) ?? TextMesher.width(text.string, scale: text.scale)
        }
    }

    @discardableResult
    public func pointer(_ event: PointerEvent) -> Bool {
        guard let lastFrame else { return false }
        return host.pointer(event, in: lastFrame)
    }

    /// The pointer moved with no button down, or left the view (nil).
    public func hover(at position: RenderPoint?) { host.hover(at: position) }

    /// A wheel or trackpad scroll at `position`; `delta` is how far the content should move, in points.
    @discardableResult
    public func scroll(at position: RenderPoint, by delta: RenderPoint) -> Bool {
        guard let lastFrame else { return false }
        return host.scroll(at: position, by: delta, in: lastFrame)
    }

    /// Cancels the pointer sequence in progress; a held press is told it was cancelled.
    @XUIActor
    public func cancelPointers() { host.cancelPointers() }

    /// A secondary click at `position`: opens the context menu of the view under it, if it has one.
    @discardableResult
    public func contextClick(at position: RenderPoint) -> Bool {
        host.contextClick(at: position)
    }

    /// A hardware key press. Returns whether a focused text field consumed it.
    @discardableResult
    public func key(_ event: KeyEvent) -> Bool {
        host.key(event)
    }

    /// Text from the on-screen keyboard or an input method.
    @discardableResult
    public func textInput(_ event: TextInputEvent) -> Bool {
        host.textInput(event)
    }

    /// Creates a server for this session when enabled by the app configuration.
    /// The host supplies a capture of the presented surface and redraw callback.
    public func mcpServer(port: UInt16 = 47321,
                          capture: @escaping XUIMCPServer.Capture,
                          sizedCapture: XUIMCPServer.SizedCapture? = nil,
                          diagnostics: XUIMCPServer.Diagnostics? = nil,
                          tools: [XUIMCPTool] = [],
                          invalidate: @escaping @Sendable () -> Void) -> XUIMCPServer? {
        guard app.configuration.mcpEnabled else { return nil }
        return XUIMCPServer(port: port,
            state: { [weak self] in
                guard let self else { throw XUIMCPError.noFrame }
                return try self.mcpState()
            }, tap: { [weak self] id in
                guard let self else { throw XUIMCPError.noFrame }
                let handled = try self.mcpTap(id: id)
                if handled { invalidate() }
                return handled
            }, pointer: { [weak self] phase, x, y in
                guard let self else { throw XUIMCPError.noFrame }
                let converted: PointerPhase
                switch phase {
                case "began": converted = .began
                case "moved": converted = .moved
                case "ended": converted = .ended
                case "cancelled": converted = .cancelled
                default: throw XUIMCPError.invalidRequest("Invalid pointer phase")
                }
                let handled = self.pointer(PointerEvent(phase: converted, position: RenderPoint(x: Float(x), y: Float(y))))
                if handled { invalidate() }
                return handled
            }, capture: capture, sizedCapture: sizedCapture, diagnostics: diagnostics, tools: tools)
    }
}

/// Drives an `XApp` through declaration, scene compilation, and the renderer
/// boundary for one display frame.
///
/// A platform shell owns the actual display link or event loop and calls
/// `frame(at:)`. This keeps platform lifecycle code outside the declarative
/// XUI package while giving it one stable entry point.
@XUIActor
public final class XAppDriver<App: XApp> {
    public let session: XAppSession<App>
    public let renderer: any XRenderer

    public init(_ app: App, renderer: any XRenderer) {
        self.session = XAppSession(app)
        self.renderer = renderer
    }

    private var epoch: Double?

    @discardableResult
    public func frame(
        at time: Double,
        framebuffer: RenderSize? = nil,
        fit: Bool = true
    ) async -> CompiledFrame {
        let t0 = FrameProbe.now
        let logicalSize = session.host.size
        let framebufferSize = framebuffer ?? logicalSize
        let textureRenderer = renderer as? any XTextureRenderer
        let scale = logicalSize.width > 0 ? framebufferSize.width / logicalSize.width : 1
        let xFrame = await session.render(time: time, pixelScale: scale, useFonts: textureRenderer != nil)
        let t1 = FrameProbe.now
        let compiled = SceneCompiler.compile(
            xFrame.scene,
            canvas: logicalSize,
            framebuffer: framebufferSize,
            fit: fit,
            fonts: session.host.fonts
        )
        let t2 = FrameProbe.now
        if let textureRenderer {
            for update in session.takeFontTextureUpdates() { update.apply(to: textureRenderer) }
        }
        let start = epoch ?? time
        epoch = start
        renderer.render(compiled, time: Float(time - start))
        FrameProbe.record(build: t1 - t0, compile: t2 - t1, submit: FrameProbe.now - t2)
        return compiled
    }
}

/// Creates a persistent session for a declarative XApp.
@XUIActor
public enum XApplication {
    public static func session<App: XApp>(_ app: App) -> XAppSession<App> {
        XAppSession(app)
    }

    public static func runtime<App: XApp>(
        _ app: App,
        renderer: any XRenderer,
        framebuffer: RenderSize? = nil,
        fit: Bool = true
    ) -> XApplicationRuntime<App> {
        XApplicationRuntime(
            app,
            renderer: renderer,
            framebuffer: framebuffer,
            fit: fit
        )
    }
}
