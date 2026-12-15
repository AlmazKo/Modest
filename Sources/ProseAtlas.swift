import AppKit
import Metal

/// The glyphs of text that is not set in cells: a Markdown page's prose, in the system's font, each glyph as wide
/// as it is. CoreText rasterises a glyph once, as it does for the editor's atlas — the same hinting, the same
/// bitmaps other Mac apps show — and where the glyphs stand is CoreText's too (the typesetter that breaks the lines).
/// What differs from `GlyphAtlas` is only the grid: here every glyph has its own box, packed in shelves.
/// Coverage in one texture, glyphs with colours of their own (emoji) in another, as there.
@MainActor final class ProseAtlas {
    /// A glyph in the atlas: its box there, and where that box goes from the pen on the baseline (y down).
    struct Slot {
        var u: Float, v: Float, w: Float, h: Float
        var dx: Float, dy: Float
        var picture: Bool
    }

    static let shared = ProseAtlas()

    let texture: MTLTexture
    let pictures: MTLTexture
    /// Set when the atlas filled up and was started again mid-frame: slots handed out before are stale.
    var didReset = false

    private struct Key: Hashable { var font: Int32; var glyph: CGGlyph }
    private struct Shelf { var x = 0, y = 0, height = 0 }
    private static let size = 2048, pictureSize = 1024
    private var slots = [Key: Slot?]()
    private var fonts = [CTFont](), fontIndex = [String: Int32]()
    private var coverage = Shelf(), colour = Shelf()

    private init() {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: Self.size, height: Self.size, mipmapped: false)
        d.storageMode = .shared
        texture = GPU.device.makeTexture(descriptor: d)!
        let pd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: Self.pictureSize, height: Self.pictureSize, mipmapped: false)
        pd.storageMode = .shared
        pictures = GPU.device.makeTexture(descriptor: pd)!
    }

    /// The number a font is known by here: a face at a size. (A run's font is CoreText's choice — a fallback for
    /// a script the asked-for font has not got — so fonts are met as they come.)
    func index(of font: CTFont) -> Int32 {
        let name = "\(CTFontCopyPostScriptName(font))|\(CTFontGetSize(font))"
        if let known = fontIndex[name] { return known }
        fonts.append(font)
        fontIndex[name] = Int32(fonts.count - 1)
        return Int32(fonts.count - 1)
    }

    /// nil: the glyph has no ink (a space).
    func slot(font: Int32, glyph: CGGlyph) -> Slot? {
        let key = Key(font: font, glyph: glyph)
        if let known = slots[key] { return known }
        let made = rasterize(fonts[Int(font)], glyph)
        slots[key] = made
        return made
    }

    private func rasterize(_ font: CTFont, _ glyph: CGGlyph) -> Slot? {
        var g = glyph, box = CGRect.zero
        CTFontGetBoundingRectsForGlyphs(font, .horizontal, &g, &box, 1)
        guard box.width > 0, box.height > 0 else { return nil }
        // A pixel of air round the ink: smoothing reaches past the outline.
        let x0 = Int(box.minX.rounded(.down)) - 1, y0 = Int(box.minY.rounded(.down)) - 1
        let w = Int(box.maxX.rounded(.up)) + 1 - x0, h = Int(box.maxY.rounded(.up)) + 1 - y0
        let picture = CTFontGetSymbolicTraits(font).contains(.traitColorGlyphs)
        let limit = picture ? Self.pictureSize : Self.size
        guard w < limit, h < limit else { return nil }
        var shelf = picture ? colour : coverage
        if shelf.x + w > limit { shelf.x = 0; shelf.y += shelf.height; shelf.height = 0 }
        if shelf.y + h > limit {   // full: begin again, and say so — the frame under way is built anew
            slots.removeAll(keepingCapacity: true)
            coverage = Shelf(); colour = Shelf()
            shelf = Shelf()
            didReset = true
        }
        let at = (x: shelf.x, y: shelf.y)
        shelf.x += w
        shelf.height = max(shelf.height, h)
        if picture { colour = shelf } else { coverage = shelf }

        var position = CGPoint(x: CGFloat(-x0), y: CGFloat(-y0))
        if picture {
            guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue), let data = context.data else { return nil }
            CTFontDrawGlyphs(font, &g, &position, 1, context)
            pictures.replace(region: MTLRegionMake2D(at.x, at.y, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: w * 4)
        } else {
            guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue), let data = context.data else { return nil }
            context.setShouldSmoothFonts(false)
            context.setAllowsFontSubpixelQuantization(false)
            context.setFillColor(gray: 1, alpha: 1)
            CTFontDrawGlyphs(font, &g, &position, 1, context)
            texture.replace(region: MTLRegionMake2D(at.x, at.y, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: w)
        }
        return Slot(u: Float(at.x), v: Float(at.y), w: Float(w), h: Float(h), dx: Float(x0), dy: Float(-(y0 + h)), picture: picture)
    }
}
