import AppKit
import Metal
import QuartzCore

/// What stands in the editor's place and is not the editor — a CSV file's table, a Markdown file's page — is one of
/// these: a view with a Metal layer of its own, filled by the editor's renderer. The layer, the frames and their
/// pacing, the style and the snapshot are here; a subclass says what is drawn (`build`) and takes the mouse and keys.
/// Everything is in pixels, as in the editor.
@MainActor class MetalCanvas: NSView {
    private(set) var metalLayer = CAMetalLayer()
    /// The editor's own atlas: the text's font at its size.
    private(set) var atlas: GlyphAtlas!
    private(set) var theme = Theme.ideaLight
    private(set) var scale: CGFloat = 2
    /// The frame: rectangles and glyphs, painted in order. `batches` cuts it into runs that read other textures
    /// (a larger font's atlas, a picture); with none, all of it reads `atlas`.
    var inst = [Instance]()
    var batches = [GPU.Batch]()
    private(set) var viewW = 0, viewH = 0   // the drawable's size, pixels
    private var clearColor = MTLClearColor(red: 1, green: 1, blue: 1, alpha: 1)

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        NotificationCenter.default.addObserver(self, selector: #selector(restyle), name: Settings.changed, object: nil)
        restyle()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func makeBackingLayer() -> CALayer {
        EditorView.prepare(metalLayer)
        return metalLayer
    }

    // MARK: For a subclass

    /// Fills `inst` (and `batches`) with the frame.
    func build() {}
    /// The font, the theme or the screen's scale changed. `atlasChanged`: the cells are another size.
    func styleChanged(atlasChanged: Bool) {}
    /// The view is another size (`viewW`, `viewH`).
    func sizeChanged() {}
    /// An atlas other than `atlas` was restarted while the frame was built: its glyphs are to be asked for again.
    func otherAtlasReset() -> Bool { false }

    // MARK: Style

    var font: NSFont { Settings.font(family: Settings.fontFamily, size: Settings.fontSize) as NSFont }
    var page: NSColor { theme.background }
    var ink: NSColor { NSColor(packed: theme.fg) }

    @objc private func restyle() {
        scale = window?.backingScaleFactor ?? Boot.scale
        theme = Theme.named(Settings.themeFamily, dark: effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        let was = atlas?.key
        atlas = EditorView.atlas(scale: scale)
        let c = theme.background
        clearColor = MTLClearColor(red: c.redComponent, green: c.greenComponent, blue: c.blueComponent, alpha: 1)
        styleChanged(atlasChanged: was != atlas.key)
        resizeDrawable()
    }

    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); restyle() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window != nil { restyle() } }

    // MARK: Frames

    override func setFrameSize(_ newSize: NSSize) {
        let same = newSize == frame.size
        super.setFrameSize(newSize)
        guard !same || viewW == 0 else { return }   // (AppKit sets the same size on every layout pass: no frame for that)
        resizeDrawable()
    }

    private func resizeDrawable() {
        viewW = Int((bounds.width * scale).rounded())
        viewH = Int((bounds.height * scale).rounded())
        metalLayer.contentsScale = scale
        let drawable = !isHidden && viewW > 0 && viewH > 0
        metalLayer.drawableSize = drawable ? CGSize(width: viewW, height: viewH) : CGSize(width: 1, height: 1)
        sizeChanged()
        redraw()
    }

    // Hidden or out of the window it holds no drawables: a layer gives back those it handed out only when it is gone.
    override func viewDidHide() {
        super.viewDidHide()
        let fresh = CAMetalLayer()
        EditorView.prepare(fresh)
        fresh.contentsScale = scale
        fresh.drawableSize = CGSize(width: 1, height: 1)
        fresh.frame = metalLayer.frame
        metalLayer = fresh
        layer = fresh
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        guard viewW > 0, viewH > 0 else { return }
        metalLayer.drawableSize = CGSize(width: viewW, height: viewH)
        redraw()
    }

    private var redrawScheduled = false
    private var frameLink: CADisplayLink?
    private var frameWanted = false, idleRefreshes = 0, fallbackArmed = false

    isolated deinit { frameLink?.invalidate() }

    /// A frame at the end of this turn of the run loop: for what a key or a click changed.
    func redraw() {
        if frameLink?.isPaused == false { drawWithScreen(); return }
        guard !redrawScheduled else { return }
        redrawScheduled = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.redrawScheduled else { return }
                self.redrawScheduled = false
                self.drawFrame()
            }
        }
    }

    /// A frame at the screen's next refresh: for what moves under the fingers.
    func drawWithScreen() {
        frameWanted = true
        idleRefreshes = 0
        if frameLink == nil {
            let link = displayLink(target: CanvasTicks(self), selector: #selector(CanvasTicks.tick(_:)))
            link.add(to: .main, forMode: .common)
            frameLink = link
        }
        frameLink?.isPaused = false
        // Should the screen not call (a window that is not on one), the frame comes anyway, a little late — as the editor's does.
        if !fallbackArmed {
            fallbackArmed = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self else { return }
                self.fallbackArmed = false
                if self.frameWanted { self.frameWanted = false; self.drawFrame() }
            }
        }
    }

    fileprivate func screenRefresh(_ link: CADisplayLink) {
        guard frameWanted else {
            idleRefreshes += 1
            if idleRefreshes > 6 { link.isPaused = true }
            return
        }
        frameWanted = false
        drawFrame()
    }

    private func drawFrame() {
        guard viewW > 0, viewH > 0, window != nil, !isHidden else { return }
        metalLayer.presentsWithTransaction = true   // every frame the same way: one without it makes the next wait a second
        let t0 = DispatchTime.now().uptimeNanoseconds
        guard let drawable = metalLayer.nextDrawable() else { return }
        redrawScheduled = false
        Trace.mark("canvas frame, drawable waited \((DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000) ms")
        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = drawable.texture
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].storeAction = .store
        rpd.colorAttachments[0].clearColor = clearColor
        let cb = render(rpd)
        cb.commit()
        cb.waitUntilScheduled()
        drawable.present()
    }

    private func render(_ rpd: MTLRenderPassDescriptor) -> MTLCommandBuffer {
        build()
        var again = otherAtlasReset()
        if atlas.didReset { atlas.didReset = false; again = true }
        if again { build() }
        return GPU.pass(inst, rpd, width: viewW, height: viewH, atlas: atlas, batches: batches)
    }

    /// Debug: the current frame rendered offscreen.
    func snapshot() -> CGImage? {
        let w = viewW, h = viewH
        guard w > 0, h > 0 else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        d.usage = .renderTarget
        d.storageMode = .shared
        let tex = GPU.device.makeTexture(descriptor: d)!
        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = tex
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].storeAction = .store
        rpd.colorAttachments[0].clearColor = clearColor
        let cb = render(rpd)
        cb.commit()
        cb.waitUntilCompleted()
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        tex.getBytes(&pixels, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        return CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info)?.makeImage()
    }
}

/// The display link holds its target strongly; through this weak hop a closed canvas still goes away.
@MainActor private final class CanvasTicks: NSObject {
    private weak var canvas: MetalCanvas?
    init(_ canvas: MetalCanvas) { self.canvas = canvas }
    @objc func tick(_ link: CADisplayLink) {
        if let canvas { canvas.screenRefresh(link) } else { link.invalidate() }
    }
}
