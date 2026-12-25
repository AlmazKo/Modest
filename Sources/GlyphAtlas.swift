import AppKit
import Metal

struct AtlasKey: Equatable {
    var family: String
    var face = "", bold = ""   // the weights chosen within the family
    var ligatures = true
    var size: CGFloat   // pixels
    var spacing: Double

    static func current(scale: CGFloat) -> AtlasKey {
        AtlasKey(family: Settings.fontFamily, face: Settings.fontFace, bold: Settings.fontBoldFace, ligatures: Settings.ligatures, size: Settings.fontSize * scale, spacing: Settings.lineSpacing)
    }
}

/// R8 coverage atlas of fixed-size cells, filled on demand through CoreText (so font fallback works).
///
/// Why bitmaps in an atlas, and not distance fields or curves drawn by the GPU: the text is monospaced and
/// its size seldom changes, so a glyph is rasterised once and then costs one textured quad. CoreText does the
/// rasterising, which keeps the system's own hinting and smoothing — the text is pixel for pixel what other
/// Mac apps show — where a distance field blurs at these sizes. A whole frame is one instanced draw call,
/// built in a fraction of a millisecond. The price is the grid: proportional fonts and scripts whose glyphs
/// depend on their neighbours do not fit in cells.
final class GlyphAtlas {
    let key: AtlasKey
    let cellW: Int, cellH: Int
    private(set) var texture: MTLTexture
    /// Glyphs that bring colours of their own — emoji — are kept apart, in colour; the rest are coverage only.
    private(set) var pictures: MTLTexture
    /// Set when the atlas overflowed and was restarted mid-frame: slots handed out earlier are stale.
    private var didReset = false
    private var pictureOverflow = false

    /// Where an underline and a strikethrough go, from the cell top, and how thick they are.
    let underlineY: Int, strikeY: Int, lineThickness: Int

    private let font: CTFont
    private let fonts: [CTFont]     // regular, bold, italic, bold italic (Kind.bold | Kind.italic indexes it)
    private let baseline: CGFloat   // from the cell bottom
    private let ctx: CGContext
    private let paper, ink: Int
    private let coverage: [UInt8]
    private var cols: Int, rows: Int
    private var next = 0
    private var nextPicture = 0
    private var pictureCols: Int, pictureRows: Int
    private let pictureCtx: CGContext
    private static let pictureFlag: Int32 = 1 << 30
    private var ascii = [Int32](repeating: -1, count: 512)   // 128 per style
    private var other = [UInt64: Int32]()
    /// Ligatures: a run of punctuation the font draws as one shape is kept as a row of cells, one per
    /// character, so it is drawn and scrolled like any other text. Keyed by the run and its style; -1 for a
    /// run the font has nothing special for, which is most of them.
    private var ligatures = [UInt64: Int32]()
    private var ligatureCells = [Int32]()
    private var wide: CGContext?
    static let ligatureLimit = 8
    /// What a ligature can be made of: ASCII punctuation, without quotes, commas and round brackets.
    static let joins: [Bool] = (0..<128).map { c in "!#$%&*+-./:;<=>?@\\^_|~[]{}".utf16.contains(UInt16(c)) }

    // Core Text adjusts stroke weight to the contrast and polarity of the text. Use the
    // theme's normal text for every style so syntax colours can still share one mask.
    private static func gray(_ color: UInt32) -> Int {
        let r = Int(color & 255), g = Int(color >> 8 & 255), b = Int(color >> 16 & 255)
        return (54 * r + 183 * g + 19 * b + 128) >> 8
    }

    func matches(_ key: AtlasKey, theme: Theme) -> Bool {
        self.key == key && paper == Self.gray(theme.bg) && ink == Self.gray(theme.fg)
    }

    init(key: AtlasKey, theme: Theme, device: MTLDevice) {
        self.key = key
        let bg = Self.gray(theme.bg), fg = Self.gray(theme.fg)
        paper = bg; ink = fg
        let contrast = fg == bg ? 1 : fg - bg
        coverage = (0...255).map { UInt8(clamping: (($0 - bg) * 255 + contrast / 2) / contrast) }
        fonts = Settings.fonts(family: key.family, face: key.face, bold: key.bold, size: key.size)
        font = fonts[0]
        let ascent = CTFontGetAscent(self.font), descent = CTFontGetDescent(self.font), leading = CTFontGetLeading(self.font)
        var glyph = CGGlyph(0), ch = UniChar(77), advance = CGSize.zero
        CTFontGetGlyphsForCharacters(self.font, &ch, &glyph, 1)
        CTFontGetAdvancesForGlyphs(self.font, .horizontal, &glyph, &advance, 1)
        let natural = ascent + descent + leading
        cellW = max(1, Int(advance.width.rounded()))
        cellH = max(1, Int((natural * key.spacing).rounded()))
        baseline = ((CGFloat(cellH) - natural) / 2 + descent + leading).rounded()
        lineThickness = max(1, Int(CTFontGetUnderlineThickness(self.font).rounded()))
        underlineY = min(cellH - lineThickness, cellH - Int(baseline) + max(1, Int(abs(CTFontGetUnderlinePosition(self.font)).rounded())))
        strikeY = cellH - Int(baseline) - Int((CTFontGetXHeight(self.font) / 2).rounded())

        let size = 1024
        cols = size / cellW; rows = size / cellH
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: size, height: size, mipmapped: false)
        d.storageMode = .shared
        texture = device.makeTexture(descriptor: d)!
        let pictureSize = 512
        pictureCols = pictureSize / cellW; pictureRows = pictureSize / cellH
        let pd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: pictureSize, height: pictureSize, mipmapped: false)
        pd.storageMode = .shared
        pictures = device.makeTexture(descriptor: pd)!
        pictureCtx = CGContext(data: nil, width: cellW * 2, height: cellH, bitsPerComponent: 8, bytesPerRow: cellW * 8, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx = CGContext(data: nil, width: cellW * 2, height: cellH, bitsPerComponent: 8, bytesPerRow: cellW * 2,
                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setShouldSmoothFonts(true)
        ctx.setAllowsFontSubpixelQuantization(false)
        for c in UInt16(33)...126 { ascii[Int(c)] = rasterize(c, 0, 0) }   // the first frame finds these ready
    }

    /// Atlas pixel origin of the cell for a UTF-16 unit — or for two of them drawn as one: a surrogate pair, a
    /// character and the selector that makes an emoji of it. Those, and a wide character, take two cells.
    /// `picture`: the glyph has colours of its own and is in `pictures`.
    func slot(_ hi: UInt16, _ lo: UInt16 = 0, style: UInt8 = 0) -> (u: Float, v: Float, picture: Bool) {
        let face = Int(style & 3)
        let key = UInt64(face) << 32 | (lo == 0 ? UInt64(hi) : UInt64(hi) << 16 | UInt64(lo))
        let fast = lo == 0 && hi < 128 ? face * 128 + Int(hi) : -1
        var s = fast >= 0 ? ascii[fast] : (other[key] ?? -1)
        if s < 0 {
            s = rasterize(hi, lo, face)
            if fast >= 0 { ascii[fast] = s } else { other[key] = s }
        }
        if s & GlyphAtlas.pictureFlag != 0 {
            let p = Int(s & ~GlyphAtlas.pictureFlag)
            return (Float(p % pictureCols * cellW), Float(p / pictureCols * cellH), true)
        }
        return (Float(Int(s) % cols * cellW), Float(Int(s) / cols * cellH), false)
    }

    /// First retry with an empty cache. Only grow if a single frame needs more slots.
    func retryIfNeeded(_ build: () -> Void) {
        var clean = false
        while didReset {
            if clean {
                let old = pictureOverflow ? pictures : texture
                let side = old.width * 2
                guard side <= (pictureOverflow ? 4096 : 8192) else { break }
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: old.pixelFormat, width: side, height: side, mipmapped: false)
                d.storageMode = .shared
                guard let larger = old.device.makeTexture(descriptor: d) else { break }
                if pictureOverflow {
                    pictures = larger
                    pictureCols = side / cellW; pictureRows = side / cellH
                } else {
                    texture = larger
                    cols = side / cellW; rows = side / cellH
                }
            }
            forget()
            didReset = false
            clean = true
            build()
        }
    }

    private func forget(picture: Bool = false) {
        pictureOverflow = picture
        next = 0; nextPicture = 0
        ascii = [Int32](repeating: -1, count: 512); other.removeAll(); ligatures.removeAll(); ligatureCells.removeAll()
        didReset = true
    }

    /// The cells of a run of 2...ligatureLimit joining characters, as an index for `ligatureSlot`; -1 when
    /// the font draws the run as the plain characters it is made of.
    func ligature(_ run: UnsafePointer<UInt16>, _ count: Int, style: UInt8 = 0) -> Int32 {
        let face = Int(style & 3)
        var key = UInt64(face) | UInt64(count) << 2
        for i in 0..<count { key |= UInt64(run[i] & 0x7F) << UInt64(6 + i * 7) }
        if let known = ligatures[key] { return known }
        let made = shape(run, count, face)
        ligatures[key] = made
        return made
    }

    func ligatureSlot(_ run: Int32, _ index: Int) -> (u: Float, v: Float) {
        let s = Int(ligatureCells[Int(run) + index])
        return (Float(s % cols * cellW), Float(s / cols * cellH))
    }

    private func shape(_ chars: UnsafePointer<UInt16>, _ count: Int, _ face: Int) -> Int32 {
        let font = fonts[face]
        let attr = NSAttributedString(string: String(utf16CodeUnits: chars, count: count), attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ])
        let runs = CTLineGetGlyphRuns(CTLineCreateWithAttributedString(attr)) as? [CTRun] ?? []
        var plain = [CGGlyph](repeating: 0, count: count)
        CTFontGetGlyphsForCharacters(font, chars, &plain, count)
        var glyphs = [CGGlyph](), positions = [CGPoint](), runFonts = [CTFont]()
        for run in runs {
            let n = CTRunGetGlyphCount(run)
            var g = [CGGlyph](repeating: 0, count: n), p = [CGPoint](repeating: .zero, count: n)
            CTRunGetGlyphs(run, CFRange(location: 0, length: n), &g)
            CTRunGetPositions(run, CFRange(location: 0, length: n), &p)
            let used = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName as String].map { $0 as! CTFont } ?? font
            glyphs += g; positions += p
            runFonts += [CTFont](repeating: used, count: n)
        }
        // A glyph a character, each in the font asked for, and not the ones the characters have by themselves.
        guard glyphs.count == count, glyphs != plain, runFonts.allSatisfy({ CFEqual($0, font) }) else { return -1 }
        var advance = CGSize.zero
        CTFontGetAdvancesForGlyphs(font, .horizontal, &plain, &advance, 1)
        if next + count > cols * rows { forget() }
        let limit = GlyphAtlas.ligatureLimit
        if wide == nil {
            wide = CGContext(data: nil, width: cellW * limit, height: cellH, bitsPerComponent: 8, bytesPerRow: cellW * limit,
                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            wide?.setShouldSmoothFonts(true)
            wide?.setAllowsFontSubpixelQuantization(false)
        }
        guard let wide else { return -1 }
        prepare(wide)
        // Each glyph goes where its cell begins: the font's advance is not a whole number of pixels, and
        // left to add up it would walk the shape away from the grid.
        let step = advance.width
        for i in 0..<count {
            positions[i].x += CGFloat(i) * (CGFloat(cellW) - step)
            positions[i].y += baseline
        }
        CTFontDrawGlyphs(font, glyphs, positions, count, wide)
        normalize(wide, width: cellW * count)
        let first = Int32(ligatureCells.count)
        for i in 0..<count {
            let s = next
            next += 1
            ligatureCells.append(Int32(s))
            texture.replace(region: MTLRegionMake2D(s % cols * cellW, s / cols * cellH, cellW, cellH), mipmapLevel: 0,
                            withBytes: wide.data! + i * cellW, bytesPerRow: wide.bytesPerRow)
        }
        return first
    }

    private func prepare(_ context: CGContext) {
        context.setFillColor(gray: CGFloat(paper) / 255, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.setFillColor(gray: CGFloat(ink) / 255, alpha: 1)
    }

    // Convert the opaque bitmap back to R8 coverage once, when inserting the glyph.
    private func normalize(_ context: CGContext, width: Int) {
        let pixels = context.data!.assumingMemoryBound(to: UInt8.self)
        let stride = context.bytesPerRow
        for y in 0..<cellH {
            let row = pixels + y * stride
            for x in 0..<width { row[x] = coverage[Int(row[x])] }
        }
    }

    private func rasterize(_ hi: UInt16, _ lo: UInt16, _ face: Int) -> Int32 {
        let wide = lo != 0 || isWideUnit(hi)
        let str = String(utf16CodeUnits: lo != 0 ? [hi, lo] : [hi], count: lo != 0 ? 2 : 1)
        let attr = NSAttributedString(string: str, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): fonts[face],
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ])
        let line = CTLineCreateWithAttributedString(attr)
        // An emoji comes from a font of pictures: it is drawn in colour, into the atlas kept for those.
        let coloured = (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).contains { run in
            guard let font = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName as String] else { return false }
            return CTFontGetSymbolicTraits(font as! CTFont).contains(.traitColorGlyphs)
        }
        if coloured {
            if nextPicture % pictureCols == pictureCols - 1 { nextPicture += 1 }   // both cells on one row
            if nextPicture + 2 > pictureCols * pictureRows { forget(picture: true) }
            let s = nextPicture
            nextPicture += 2
            pictureCtx.clear(CGRect(x: 0, y: 0, width: cellW * 2, height: cellH))
            // Centred in its two cells: an emoji is a little narrower than they are.
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            pictureCtx.textPosition = CGPoint(x: max(0, (CGFloat(cellW * 2) - CGFloat(width)) / 2), y: baseline)
            CTLineDraw(line, pictureCtx)
            pictures.replace(region: MTLRegionMake2D(s % pictureCols * cellW, s / pictureCols * cellH, cellW * 2, cellH), mipmapLevel: 0,
                             withBytes: pictureCtx.data!, bytesPerRow: pictureCtx.bytesPerRow)
            return Int32(s) | GlyphAtlas.pictureFlag
        }
        if wide && next % cols == cols - 1 { next += 1 }
        if next + (wide ? 2 : 1) > cols * rows { forget() }
        let s = next
        next += wide ? 2 : 1
        let w = wide ? cellW * 2 : cellW
        prepare(ctx)
        ctx.textPosition = CGPoint(x: 0, y: baseline)
        CTLineDraw(line, ctx)
        normalize(ctx, width: w)
        texture.replace(region: MTLRegionMake2D(s % cols * cellW, s / cols * cellH, w, cellH), mipmapLevel: 0,
                        withBytes: ctx.data!, bytesPerRow: ctx.bytesPerRow)
        return Int32(s)
    }
}
