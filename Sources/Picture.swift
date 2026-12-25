import AppKit
import ImageIO
import Metal

/// A decoded file or Git blob. A missing side in a comparison has zero extent.
struct PictureSource: @unchecked Sendable {
    var raster: CGImage?
    var vector: NSImage?
    var w = 0, h = 0
    var format = ""
    var frames = 1

    // A picture must not pass through the full text reader before the preview
    // can enforce its own size limit. Keep SVG and mislabeled text editable.
    static func binary(_ url: URL) -> Bool {
        guard PictureCanvas.extensions.contains(url.pathExtension.lowercased()),
              let prefix = DocumentFile.prefix(url, count: FileEncoding.binaryProbeBytes) else { return false }
        return !FileEncoding.isText(prefix)
    }

    static func read(_ url: URL, data: Data? = nil, density: Double, maxPixels: Int? = nil) -> PictureSource? {
        guard let data = data ?? (try? DocumentFile.read(url, limit: 256 << 20)) else { return nil }
        var result = PictureSource()
        if url.pathExtension.lowercased() == "svg" {
            let image = NSImage(data: data)
            if let image, image.size.width >= 1, image.size.height >= 1 {
                guard image.size.width * density < Double(Int.max), image.size.height * density < Double(Int.max) else { return nil }
                result.vector = image
                // A drawing has no pixels of its own: at 100% a point of it is a point of the screen, as a browser shows it.
                result.w = Int((image.size.width * density).rounded()); result.h = Int((image.size.height * density).rounded())
                result.format = "SVG"
            }
        } else {
            let source = CGImageSourceCreateWithData(data as CFData, nil)
            guard let source, CGImageSourceGetCount(source) > 0 else { return nil }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let side = max(properties?[kCGImagePropertyPixelWidth] as? Int ?? 0, properties?[kCGImagePropertyPixelHeight] as? Int ?? 0)
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: max(side, 1)]
            if let maxPixels {
                let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
                let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
                guard width > 0, height > 0, width <= maxPixels / height else { return nil }
            }
            if side > 0, let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                result.raster = image
                result.w = image.width; result.h = image.height
                result.format = PictureCanvas.name(ofType: CGImageSourceGetType(source) as String?, url)
                if result.format == "GIF" { result.frames = CGImageSourceGetCount(source) }   // (an icon's many sizes are not frames)
            }
        }
        guard result.w > 0, result.h > 0 else { return nil }
        if let maxPixels, result.w > maxPixels / result.h { return nil }
        return result
    }

    func bitmap(x: Int, y: Int, w: Int, h: Int, zoom: Double, offset: CGPoint = .zero) -> [UInt8]? {
        guard w > 0, h > 0, w <= 64_000_000 / h else { return nil }
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let shownW = Double(self.w) * zoom, shownH = Double(self.h) * zoom
        let whole = CGRect(x: offset.x - Double(x), y: Double(y + h) - shownH - offset.y, width: shownW, height: shownH)   // (a bitmap's origin is its bottom)
        let drawn: Bool = bytes.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
            context.interpolationQuality = zoom >= 1 ? .none : .high
            if let raster {
                context.draw(raster, in: whole)
            } else if let vector {
                let was = NSGraphicsContext.current
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
                vector.draw(in: whole, from: .zero, operation: .sourceOver, fraction: 1)
                NSGraphicsContext.current = was
            } else {
                return false
            }
            return true
        }
        return drawn ? bytes : nil
    }
}

/// A picture file in the editor's place: shown whole when it fits, zoomed and panned when asked, on a chessboard
/// where it is clear, with a grid of its pixels when they are large enough to tell apart. For looking — nothing
/// here changes the file. Drawn by the editor's Metal renderer, like the table and the page.
///
/// The renderer draws a picture texel for texel, so the picture is not scaled by the GPU: the part of it in sight
/// (and a margin round it) is set at the zoom's size into a texture — a `tile` — and set again when the zoom
/// changes or the view is panned out of it.
@MainActor final class PictureCanvas: ZoomCanvas {
    let url: URL
    /// The zoom, the toggles or the picture itself changed: the status bar and the toolbar say them.
    var onChange: (() -> Void)?
    /// The file turned out not to be a picture that can be read.
    var onFail: (() -> Void)?

    /// The file names a picture is known by. What is in one is found out when it is read.
    nonisolated static let extensions: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "tiff", "tif", "bmp", "ico", "icns", "svg"]
    static func handles(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }

    private var source = PictureSource()
    private(set) var comparison: ImageComparison?
    var onCancel: (() -> Void)?
    var mode: ImageComparison.Mode = .wipe {
        didSet {
            if (mode == .split) != (oldValue == .split) {
                let oldWidth = Double(oldValue == .split ? viewW / 2 : viewW)
                let center = shownW <= oldWidth ? shownW / 2 : panX + oldWidth / 2
                panX = center - Double(roomW) / 2
                refit()
            }
            redraw()
            onChange?()
        }
    }
    var splitPosition = 0.5 { didSet { drawWithScreen() } }
    var opacity = 50 { didSet { drawWithScreen() } }
    var threshold = 0 { didSet { drawWithScreen() } }
    var peek: Bool? { didSet { redraw() } }
    private var roomW: Int { mode == .split ? viewW / 2 : viewW }
    /// The picture's own size, in its pixels (an SVG's: its points, at the screen's density).
    private(set) var pixels = (w: 0, h: 0)
    private(set) var format = ""
    private(set) var frames = 1
    private var loaded: Bool { pixels.w > 0 }

    /// Screen pixels to one pixel of the picture.
    private(set) var zoom = 1.0
    /// The zoom follows the window: the whole picture in sight, never larger than it is.
    private(set) var fits = true
    /// Where the view's corner is in the picture as shown, when that is larger than the view.
    private var panX = 0.0, panY = 0.0

    static let stops: [Double] = [0.02, 0.05, 0.1, 0.25, 0.33, 0.5, 0.67, 1, 1.5, 2, 3, 4, 6, 8, 12, 16, 24, 32, 64]
    /// From this zoom on a pixel is large enough for the grid's lines to stand between them.
    static let gridFrom = 8.0

    init(url: URL) {
        self.url = url
        super.init()
        load()
    }
    init(preview image: PictureSource, url: URL) {
        self.url = url
        source = image
        pixels = (image.w, image.h)
        format = image.format
        frames = image.frames
        super.init()
    }
    init(comparing pair: ImageComparison) {
        url = pair.url
        comparison = pair
        source = pair.after ?? pair.before!
        pixels = (pair.width, pair.height)
        format = source.format
        frames = source.frames
        super.init()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Reading

    private func load() {
        let url = url, density = Double(window?.backingScaleFactor ?? Boot.scale)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let read = PictureSource.read(url, density: density, maxPixels: 64_000_000)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    guard let read else { self.onFail?(); return }
                    self.source = read
                    self.pixels = (read.w, read.h); self.format = read.format; self.frames = read.frames
                    self.tile = nil
                    self.refit()
                    self.redraw()
                    self.onChange?()
                }
            }
        }
    }

    /// "public.png" — PNG; a type the system has no short name for — the file's extension.
    nonisolated static func name(ofType type: String?, _ url: URL) -> String {
        let known = ["public.png": "PNG", "public.jpeg": "JPEG", "com.compuserve.gif": "GIF", "public.heic": "HEIC", "public.heif": "HEIF",
                     "org.webmproject.webp": "WebP", "public.tiff": "TIFF", "com.microsoft.bmp": "BMP", "com.microsoft.ico": "ICO", "com.apple.icns": "ICNS"]
        return type.flatMap { known[$0] } ?? url.pathExtension.uppercased()
    }

    // MARK: The zoom and where the view stands

    private var shownW: Double { Double(pixels.w) * zoom }
    private var shownH: Double { Double(pixels.h) * zoom }
    private var fitZoom: Double {
        guard loaded, roomW > 0, viewH > 0 else { return 1 }
        return min(1, Double(roomW) / Double(pixels.w), Double(viewH) / Double(pixels.h))
    }

    /// Fit resized artwork to the same bounds. Actual size, manual zoom and the pixel diff
    /// always use original pixel coordinates, including transparent areas outside either revision.
    private var resizedPair: Bool {
        guard let a = comparison?.before, let b = comparison?.after else { return false }
        return a.w != b.w || a.h != b.h
    }
    private var alignToFit: Bool { fits && mode != .diff && resizedPair }
    private func fittedScale(_ source: PictureSource) -> Double {
        min(shownW / Double(source.w), shownH / Double(source.h))
    }

    /// Where the picture's corner is on screen: in the middle when it is smaller than the view, panned when it is larger.
    private var originX: Double { shownW <= Double(roomW) ? ((Double(roomW) - shownW) / 2).rounded() : -panX }
    private var originY: Double { shownH <= Double(viewH) ? ((Double(viewH) - shownH) / 2).rounded() : -panY }

    private func clampPan() {
        panX = min(max(0, panX), max(0, shownW - Double(roomW))).rounded()
        panY = min(max(0, panY), max(0, shownH - Double(viewH))).rounded()
    }

    private func refit() {
        guard fits else { clampPan(); return }
        zoom = fitZoom
        panX = 0; panY = 0
    }

    /// The zoom becomes `z`, with the point of the picture under `at` (view pixels; nil — the view's middle) staying there.
    private func setZoom(_ z: Double, around at: CGPoint? = nil) {
        guard loaded else { return }
        let to = min(max(z, PictureCanvas.stops.first!), PictureCanvas.stops.last!)
        var p = at ?? CGPoint(x: Double(roomW) / 2, y: Double(viewH) / 2)
        if mode == .split, p.x >= Double(viewW - roomW) { p.x -= Double(viewW - roomW) }
        let ix = (Double(p.x) - originX) / zoom, iy = (Double(p.y) - originY) / zoom
        zoom = to
        fits = false
        panX = ix * zoom - Double(p.x)
        panY = iy * zoom - Double(p.y)
        clampPan()
        redraw()
        onChange?()
    }

    @objc func zoomIn(_ sender: Any?) { setZoom(PictureCanvas.stops.first { $0 > zoom * 1.001 } ?? zoom) }
    @objc func zoomOut(_ sender: Any?) { setZoom(PictureCanvas.stops.last { $0 < zoom * 0.999 } ?? zoom) }
    /// View > Actual Size: a pixel of the picture to a pixel of the screen.
    @objc func zoomReset(_ sender: Any?) { setZoom(1) }
    func fit() {
        fits = true
        refit()
        redraw()
        onChange?()
    }
    /// The button between the two: the whole picture, or its real size.
    func toggleFit() { if offersActualSize { setZoom(1) } else { fit() } }
    /// The button shows what a press of it gives: true — the real size, false — the whole picture.
    var offersActualSize: Bool { fits || (!resizedPair && abs(zoom - fitZoom) < 0.0005 && zoom != 1) }

    /// Both are remembered for the next picture — but not when a test switches them: a test run shares the user's settings.
    var chessboard = Settings.pictureChessboard { didSet { if !quiet { Settings.pictureChessboard = chessboard }; redraw(); onChange?() } }
    var grid = Settings.pictureGrid { didSet { if !quiet { Settings.pictureGrid = grid }; redraw(); onChange?() } }
    private var quiet = false

    override func sizeChanged() {
        let oldZoom = zoom
        refit()
        if zoom != oldZoom { onChange?() }
    }
    override func styleChanged(atlasChanged: Bool) { tile = nil }

    // MARK: The tile

    var delta: ImageComparison.Delta?
    private struct Tile {
        var texture: MTLTexture
        var before: MTLTexture?, mask: MTLTexture?
        var zoom: Double
        var aligned: Bool
        var x: Int, y: Int, w: Int, h: Int
    }
    private var tile: Tile?

    /// The texture with the part of the shown picture from (x, y), `w` by `h` screen pixels. Above its real size a
    /// picture is not smoothed: its pixels are what is looked at.
    private func render(_ source: PictureSource, x: Int, y: Int, w: Int, h: Int) -> MTLTexture? {
        var factor = zoom, offset = CGPoint.zero
        if alignToFit {
            factor = fittedScale(source)
            offset = CGPoint(x: (shownW - Double(source.w) * factor) / 2, y: (shownH - Double(source.h) * factor) / 2)
        }
        guard let bytes = source.bitmap(x: x, y: y, w: w, h: h, zoom: factor, offset: offset) else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        guard let made = GPU.device.makeTexture(descriptor: d) else { return nil }
        bytes.withUnsafeBytes { made.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: w * 4) }
        return made
    }

    /// The tile that covers what is in sight, made if the one there does not.
    private func tile(covering x: Int, _ y: Int, _ w: Int, _ h: Int) -> Tile? {
        if let tile, tile.zoom == zoom, tile.aligned == alignToFit, x >= tile.x, y >= tile.y, x + w <= tile.x + tile.w, y + h <= tile.y + tile.h { return tile }
        // A quarter of the view more on every side, so that a short pan stays within it.
        let padX = roomW / 4, padY = viewH / 4
        let x0 = max(0, x - padX), y0 = max(0, y - padY)
        let x1 = min(Int(shownW.rounded(.up)), x + w + padX), y1 = min(Int(shownH.rounded(.up)), y + h + padY)
        guard let texture = render(source, x: x0, y: y0, w: x1 - x0, h: y1 - y0) else { return nil }
        var prior: MTLTexture?
        if let pair = comparison, pair.paired, let old = pair.before {
            prior = render(old, x: x0, y: y0, w: x1 - x0, h: y1 - y0)
        }
        tile = Tile(texture: texture, before: prior, zoom: zoom, aligned: alignToFit, x: x0, y: y0, w: x1 - x0, h: y1 - y0)
        return tile
    }

    // MARK: The frame

    private var down = ScrollBar(), across = ScrollBar()
    private var thumbDown: (at: Int, length: Int)? { ScrollBar.thumb(content: Int(shownH), room: viewH, offset: Int(panY), origin: 0, scale: scale) }
    private var thumbAcross: (at: Int, length: Int)? { ScrollBar.thumb(content: Int(shownW), room: roomW, offset: Int(panX), origin: 0, scale: scale) }

    private var wipeBounds: ClosedRange<Int> {
        let start = max(0, Int(originX))
        return start...max(start, min(roomW, Int(originX) + Int(ceil(shownW))))
    }

    private var cut: Int {
        let bounds = wipeBounds
        return bounds.lowerBound + Int((Double(bounds.upperBound - bounds.lowerBound) * splitPosition).rounded())
    }

    private var wiping: Bool { mode == .wipe && comparison?.paired == true && peek == nil }

    override func build() {
        inst.removeAll(keepingCapacity: true)
        batches.removeAll(keepingCapacity: true)
        guard atlas != nil, viewW > 0, viewH > 0, loaded else { return }
        if fits { zoom = fitZoom }
        clampPan()
        func rect(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ color: UInt32) {
            guard w > 0, h > 0 else { return }
            inst.append(Instance(x: Float(x), y: Float(y), w: Float(w), h: Float(h), u: -1, v: 0, color: color))
        }
        // The picture's place on screen, and the part of that in sight.
        let ox = Int(originX), oy = Int(originY), sw = Int(shownW.rounded(.up)), sh = Int(shownH.rounded(.up))
        let left = max(0, ox), top = max(0, oy), right = min(roomW, ox + sw), bottom = min(viewH, oy + sh)
        guard right > left, bottom > top else { return }
        if chessboard {
            // Light and dark squares, from the picture's own corner — they pan with it.
            let dark = theme.fg & 0x00FF_FFFF | 0x2A00_0000, light = theme.fg & 0x00FF_FFFF | 0x0D00_0000
            let side = Int(8 * scale)
            rect(left, top, right - left, bottom - top, light)
            var row = (top - oy) / side
            while oy + row * side < bottom {
                var column = (left - ox) / side
                if (row + column) % 2 != 0 { column += 1 }
                while ox + column * side < right {
                    let x = max(left, ox + column * side), y = max(top, oy + row * side)
                    rect(x, y, min(right, ox + (column + 1) * side) - x, min(bottom, oy + (row + 1) * side) - y, dark)
                    column += 2
                }
                row += 1
            }
        }
        let ground = inst.count
        if let tile = tile(covering: left - ox, top - oy, right - left, bottom - top) {
            if ground > 0 { batches.append(GPU.Batch(count: ground, atlas: atlas.texture, pictures: atlas.pictures)) }
            func image(_ texture: MTLTexture, from x: Int, to end: Int, prior: MTLTexture? = nil,
                       kind: UInt32 = 1, color: UInt32 = 0xFFFF_FFFF) {
                guard end > x else { return }
                inst.append(Instance(x: Float(x), y: Float(top), w: Float(end - x), h: Float(bottom - top),
                                     u: Float(x - ox - tile.x), v: Float(top - oy - tile.y), color: color, pad: kind))
                batches.append(GPU.Batch(count: 1, atlas: prior ?? atlas.texture, pictures: texture, comparing: prior != nil))
            }
            if let before = tile.before, peek == nil {
                switch mode {
                case .wipe:
                    image(before, from: left, to: cut)
                    image(tile.texture, from: cut, to: right)
                case .split:
                    image(before, from: left, to: right)
                case .overlay:
                    image(tile.texture, from: left, to: right, prior: before, kind: 2, color: rgb(0, UInt32(ImageComparison.Delta.limit(opacity))))
                case .diff:
                    if tile.mask == nil {
                        self.tile?.mask = delta?.texture(x: tile.x, y: tile.y, w: tile.w, h: tile.h, zoom: zoom)
                    }
                    if let mask = self.tile?.mask {
                        image(tile.texture, from: left, to: right, prior: mask, kind: 3,
                              color: rgb(0xF42678, UInt32(ImageComparison.Delta.limit(threshold))))
                    } else { image(tile.texture, from: left, to: right) }
                }
            } else {
                image(peek == false ? tile.before ?? tile.texture : tile.texture, from: left, to: right)
            }
        }
        if grid, zoom >= PictureCanvas.gridFrom {
            // A line at every pixel's edge, and round the picture.
            let line = theme.fg & 0x00FF_FFFF | 0x3000_0000, thick = 1
            var column = Int((Double(left - ox) / zoom).rounded(.down))
            while true {
                let x = ox + Int((Double(column) * zoom).rounded())
                if x > right { break }
                if x >= left { rect(x, top, thick, bottom - top, line) }
                column += 1
            }
            var row = Int((Double(top - oy) / zoom).rounded(.down))
            while true {
                let y = oy + Int((Double(row) * zoom).rounded())
                if y > bottom { break }
                if y >= top { rect(left, y, right - left, thick, line) }
                row += 1
            }
        }
        if mode == .split, let tile, let before = tile.before {
            // Duplicate the first pane's geometry, including the checkerboard and pixel grid.
            // Only the image texture differs. Both panes share the same origin and zoom.
            let count = inst.count
            let lines = count - ground - 1
            if lines > 0 { batches.append(GPU.Batch(count: lines, atlas: atlas.texture, pictures: atlas.pictures)) }
            for i in 0..<count {
                var copy = inst[i]
                copy.x += Float(viewW - roomW)
                inst.append(copy)
            }
            if ground > 0 { batches.append(GPU.Batch(count: ground, atlas: atlas.texture, pictures: atlas.pictures)) }
            batches.append(GPU.Batch(count: 1, atlas: atlas.texture, pictures: peek == false ? before : tile.texture))
            rect(roomW, 0, 1, viewH, theme.fg & 0x00FF_FFFF | 0x4400_0000)
        }
        if wiping {
            let x = cut, y = (top + bottom) / 2, r = Int(12 * scale)
            rect(x - 2, top, 5, bottom - top, rgb(0, 90))
            rect(x - 1, top, 2, bottom - top, rgb(0xFFFFFF))
            inst += smoothFill(x - r - 1, y - r - 1, 2*r + 2, 2*r + 2, r + 1, rgb(0, 90))
            inst += smoothFill(x - r, y - r, 2*r, 2*r, r, rgb(0xFFFFFF))
            for side in [-1, 1] {
                for i in -r/4...r/4 {
                    rect(x + side * (r/2 - abs(i)) - 1, y + i, 3, 1, rgb(0x252A31))
                }
            }
        }
        if let thumbDown { down.fill(&inst, edge: viewW, thumb: thumbDown, ink: theme.fg, scale: scale) }
        if let thumbAcross {
            across.fill(&inst, edge: viewH, thumb: thumbAcross, ink: theme.fg, scale: scale, across: true)
            if mode == .split {
                let other = (at: thumbAcross.at + viewW - roomW, length: thumbAcross.length)
                across.fill(&inst, edge: viewH, thumb: other, ink: theme.fg, scale: scale, across: true)
            }
        }
        let batched = batches.reduce(0) { $0 + $1.count }
        if !batches.isEmpty, inst.count > batched { batches.append(GPU.Batch(count: inst.count - batched, atlas: atlas.texture, pictures: atlas.pictures)) }
    }

    // MARK: The mouse and the keys

    override func pan(by dx: Double, _ dy: Double) {
        guard loaded else { return }
        panX += dx; panY += dy
        clampPan()
        drawWithScreen()
    }

    override func magnify(by factor: Double, around point: CGPoint) { setZoom(zoom * factor, around: point) }

    private enum Drag { case picture(CGPoint), down, across(Int), wipe }
    private var drag: Drag?

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = point(event)
        if event.clickCount == 2 { toggleFit(); return }
        let onPicture = p.y >= originY && p.y < originY + shownH && wipeBounds.contains(Int(p.x))
        if wiping, onPicture, shownW <= Double(roomW), shownH <= Double(viewH) {
            drag = .wipe
            NSCursor.resizeLeftRight.set()
            mouseDragged(with: event)
        } else if wiping, abs(Int(p.x) - cut) <= Int(15 * scale) {
            drag = .wipe
            NSCursor.resizeLeftRight.set()
        } else if let thumbDown, Int(p.x) >= viewW - ScrollBar.reach(scale) {
            down.take(pointer: Int(p.y), thumb: thumbDown); drag = .down
            mouseDragged(with: event)
        } else if let thumbAcross, Int(p.y) >= viewH - ScrollBar.reach(scale) {
            let offset = mode == .split && Int(p.x) >= viewW - roomW ? viewW - roomW : 0
            across.take(pointer: Int(p.x) - offset, thumb: thumbAcross); drag = .across(offset)
            mouseDragged(with: event)
        } else {
            drag = .picture(p)
            if shownW > Double(roomW) || shownH > Double(viewH) { NSCursor.closedHand.set() }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = point(event)
        switch drag {
        case .wipe:
            let bounds = wipeBounds
            let fraction = (p.x - Double(bounds.lowerBound)) / Double(max(1, bounds.upperBound - bounds.lowerBound))
            splitPosition = min(1, max(0, fraction))
        case .picture(let from):   // the picture is taken hold of and moved
            drag = .picture(p)
            pan(by: Double(from.x - p.x), Double(from.y - p.y))
        case .down:
            if let thumbDown, let to = down.offset(pointer: Int(p.y), thumb: thumbDown.length, content: Int(shownH), room: viewH, origin: 0) { panY = Double(to); pan(by: 0, 0) }
        case .across(let offset):
            if let thumbAcross, let to = across.offset(pointer: Int(p.x) - offset, thumb: thumbAcross.length, content: Int(shownW), room: roomW, origin: 0) { panX = Double(to); pan(by: 0, 0) }
        case nil: break
        }
    }

    override func mouseUp(with event: NSEvent) {
        drag = nil
        down.grab = nil; across.grab = nil
        NSCursor.arrow.set()
        redraw()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, let onCancel { onCancel(); return }
        if event.keyCode == 49, comparison?.paired == true {
            peek = event.modifierFlags.contains(.shift)
            return
        }
        interpretKeyEvents([event])
    }
    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49, peek != nil { peek = nil } else { super.keyUp(with: event) }
    }
    override func resignFirstResponder() -> Bool {
        if peek != nil { peek = nil }
        return super.resignFirstResponder()
    }
    private var keyStep: Double { Double(40 * scale) }
    override func moveUp(_ sender: Any?) { pan(by: 0, -keyStep) }
    override func moveDown(_ sender: Any?) { pan(by: 0, keyStep) }
    override func moveLeft(_ sender: Any?) { pan(by: -keyStep, 0) }
    override func moveRight(_ sender: Any?) { pan(by: keyStep, 0) }
    override func pageUp(_ sender: Any?) { pan(by: 0, -Double(viewH) * 0.9) }
    override func pageDown(_ sender: Any?) { pan(by: 0, Double(viewH) * 0.9) }
    override func scrollPageUp(_ sender: Any?) { pageUp(sender) }
    override func scrollPageDown(_ sender: Any?) { pageDown(sender) }
    override func insertText(_ insertString: Any) {   // + and − zoom, as they do in every picture viewer; nothing else is typed here
        switch insertString as? String {
        case "+", "=": zoomIn(nil)
        case "-": zoomOut(nil)
        case "0": fit()
        case "1": zoomReset(nil)
        case " ": pageDown(nil)
        default: NSSound.beep()
        }
    }
    override func doCommand(by selector: Selector) {
        if responds(to: selector) { perform(selector, with: nil) }
    }

    // MARK: What is said of it

    /// "1920 × 1080": the status bar's first word.
    var sizeStatus: String { loaded ? "\(pixels.w) × \(pixels.h)" : "" }
    /// "PNG, 100%" — and that only the first of several frames is shown.
    var zoomStatus: String {
        guard loaded else { return "" }
        func label(_ factor: Double) -> String {
            let percent = factor * 100
            return percent >= 10 || percent == percent.rounded() ? "\(Int(percent.rounded()))%" : String(format: "%.1f%%", percent)
        }
        if alignToFit, let a = comparison?.before, let b = comparison?.after {
            let before = label(fittedScale(a)), after = label(fittedScale(b))
            if before != after { return before + " / " + after }
        }
        return format + (frames > 1 ? " (1/\(frames))" : "") + ", " + label(zoom)
    }

    /// Debug: the picture, its zoom, what is switched on, where the view stands and how many rectangles the frame took.
    var summary: String {
        guard loaded else { return "reading" }
        build()
        var parts = ["\(pixels.w)x\(pixels.h) \(format)", zoomStatus.components(separatedBy: ", ").last ?? ""]
        if fits { parts.append("fit") }
        if chessboard { parts.append("chessboard") }
        if grid { parts.append(zoom >= PictureCanvas.gridFrom ? "grid" : "grid (too small to show)") }
        parts.append("at \(Int(originX)),\(Int(originY))")
        if let tile { parts.append("tile \(tile.w)x\(tile.h)") }
        if window?.firstResponder === self { parts.append("keys") }
        return parts.joined(separator: " | ")
    }

    func debug(_ step: String) {
        switch step {
        case "in": zoomIn(nil)
        case "out": zoomOut(nil)
        case "actual": zoomReset(nil)
        case "fit": fit()
        case "toggle": toggleFit()
        case "chess": quiet = true; chessboard.toggle(); quiet = false
        case "grid": quiet = true; grid.toggle(); quiet = false
        default:
            let parts = step.split(separator: ":").map(String.init)
            if parts.first == "zoom", parts.count == 2, let percent = Double(parts[1]) { setZoom(percent / 100) }
            if parts.first == "pan", parts.count == 3, let dx = Double(parts[1]), let dy = Double(parts[2]) { pan(by: dx, dy); redraw() }
        }
    }
}
