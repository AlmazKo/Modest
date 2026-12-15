import AppKit
import Metal

/// A Markdown file as a page, in place of its text: headings in their sizes, paragraphs wrapped to the window,
/// lists, quotes, code, tables set as the CSV table is, pictures from beside the file. For reading — the text is
/// changed in the editor, which the same button brings back. Drawn by the editor's Metal renderer (`PageCanvas`).
@MainActor final class Page: NSObject {
    let editor: EditorView
    let canvas = PageCanvas()
    var view: NSView { canvas }
    /// A link to a file was followed.
    var onOpen: ((URL) -> Void)?
    private(set) var blocks = [MarkdownBlock]()

    init(editor: EditorView, file: URL?) {
        self.editor = editor
        super.init()
        canvas.owner = self
        editor.onHighlight = { [weak self] in self?.canvas.recolour() }
        canvas.folder = file?.deletingLastPathComponent()
        editor.focusProxy = canvas
        changed()
    }

    /// The text changed — reloaded from disk, an undo: the page is read from it again.
    func changed() {
        let lines = editor.buffer.lines
        blocks = MarkdownParser.parse((0..<lines.count).map { String(decoding: lines[$0], as: UTF16.self) })
        canvas.show(blocks)
    }

    /// The editor's caret went to a line — the outline, Find: the page shows what that line became.
    func reveal(line: Int) { canvas.reveal(line: line) }

    func focus() { canvas.window?.makeFirstResponder(canvas) }

    /// Debug: what the page is made of, where it is scrolled to, what a followed link opened.
    var summary: String { canvas.summary }
}

/// The page on screen. Laid out once for a width — every row of text, every rule and ground, in pixels from the
/// page's top — and then only what is in sight is drawn. Prose is in the system's font, code in the editor's; where
/// a line breaks and where its glyphs stand is CoreText's typesetting, the glyphs are bitmaps in `ProseAtlas`, and a
/// picture is drawn where an atlas keeps its emoji.
@MainActor final class PageCanvas: MetalCanvas {
    weak var owner: Page?
    /// Where the file is: a picture's or a link's path is from here.
    var folder: URL?

    // MARK: What is laid out

    /// A glyph where the typesetter put it, from its row's left edge.
    private struct Mark { var x: Float; var font: Int32; var glyph: CGGlyph; var attr: Int32 }
    /// A stretch of a row in one attribute: what a ground, an underline or a link's place is as wide as.
    private struct Span { var x: Int, w: Int; var attr: Int32 }
    private struct Attr: Equatable { var color: UInt32 = 0; var code = false, strike = false; var link = -1 }
    /// A row of text: where it stands, how tall it is, where in it the baseline is.
    /// (`line`, and the piece of `string` it sets, are kept for the selection: which character is under a point, and where a character stands.)
    private struct Row {
        var x: Int, y: Int, h: Int, baseline: Int
        var size: CGFloat
        var marks: Range<Int>, spans: Range<Int>
        var line: CTLine, string: NSString, range: NSRange
    }
    /// A place in the page's text: a row, in the order they are read, and a character of its string.
    private struct Place: Comparable {
        var row: Int, index: Int
        static func < (a: Place, b: Place) -> Bool { a.row != b.row ? a.row < b.row : a.index < b.index }
    }
    /// A filled rectangle under or between the text: a code block's ground, a quote's bar, a rule, a table's lines.
    private struct Ground { var x: Int, y: Int, w: Int, h: Int; var color: UInt32; var round = false }
    private struct Picture { var x: Int, y: Int, w: Int, h: Int; var url: URL }
    private struct Spot { var x: Int, y: Int, w: Int, h: Int; var link: Int }

    private var blocks = [MarkdownBlock]()
    private var marks = [Mark](), spans = [Span](), attrs = [Attr](), rows = [Row](), grounds = [Ground](), pictures = [Picture](), spots = [Spot]()
    private var links = [String]()
    private var anchors = [(line: Int, y: Int)](), slugs = [String: Int]()
    private var contentH = 0, laidOutW = -1
    private var scrollY = 0
    private var opened = ""
    private let prose = ProseAtlas.shared

    // MARK: Measures (pixels)

    /// How much larger than the text each heading is set.
    private static let factors: [CGFloat] = [1, 2, 1.5, 1.25, 1.1, 1, 1]
    private static let mark = NSAttributedString.Key("modest.page.attr")

    private var cw: Int { atlas.cellW }
    private var ch: Int { atlas.cellH }
    /// The page's base size, the user's to set (`Settings.pageSize`): the prose is that, every heading a multiple of
    /// it, and the code a little under it — a fixed face reads larger than a proportional one of the same size.
    private var textSize: CGFloat { (Settings.pageSize * scale).rounded() }
    private var codeSize: CGFloat { (Settings.pageSize * 0.9 * scale).rounded() }
    private var margin: Int { Int(18 * scale) }
    private var hair: Int { max(1, Int(scale / 2)) }
    private var gap: Int { Int(textSize * 0.85) }
    private func tinted(_ color: UInt32, _ alpha: UInt32) -> UInt32 { color & 0x00FF_FFFF | alpha << 24 }
    private var band: UInt32 { tinted(theme.fg, 0x0F) }
    private var line: UInt32 { tinted(theme.fg, 0x26) }

    private var fontCache = [String: CTFont]()
    private func proseFont(_ size: CGFloat, bold: Bool = false, italic: Bool = false) -> CTFont {
        let key = "p\(size)\(bold)\(italic)"
        if let known = fontCache[key] { return known }
        var font = NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular) as CTFont
        if italic, let slanted = CTFontCreateCopyWithSymbolicTraits(font, 0, nil, .traitItalic, .traitItalic) { font = slanted }
        fontCache[key] = font
        return font
    }
    /// The editor's font: what code is set in, on the page as in the editor.
    private func codeFont(_ size: CGFloat, style: UInt8 = 0) -> CTFont {
        let key = "c\(size)\(style & 3)"
        if let known = fontCache[key] { return known }
        let font = Settings.fonts(family: Settings.fontFamily, face: Settings.fontFace, bold: Settings.fontBoldFace, size: size)[Int(style & 3)]
        fontCache[key] = font
        return font
    }
    /// A line of a font, with air: its height, and where in it the baseline is.
    private func lineBox(_ font: CTFont, spacing: CGFloat) -> (h: Int, baseline: Int) {
        let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font), h = ((ascent + descent + CTFontGetLeading(font)) * spacing).rounded(.up)
        return (Int(h), Int(((h - ascent - descent) / 2 + ascent).rounded()))
    }

    override func styleChanged(atlasChanged: Bool) { laidOutW = -1; fontCache.removeAll() }
    override func sizeChanged() {
        if viewW != laidOutW { compose() }
        window?.invalidateCursorRects(for: self)
    }
    override func otherAtlasReset() -> Bool {
        guard prose.didReset else { return false }
        prose.didReset = false
        return true
    }

    /// The code's colours are known anew — a parse of the file finished: the page is set again, once for however many
    /// parses finish together. (A page with no code in it has nothing to colour: setting it takes longer than a frame.)
    private var recolouring = false
    func recolour() {
        guard !recolouring, hasCode(blocks) else { return }
        recolouring = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            self.recolouring = false
            self.compose()
            self.redraw()
        }
    }

    private func hasCode(_ blocks: [MarkdownBlock]) -> Bool {
        blocks.contains { block in
            switch block {
            case .code: return true
            case .quote(let inner, _): return hasCode(inner)
            case .list(_, _, let items, _): return items.contains { hasCode($0.blocks) }
            default: return false
            }
        }
    }

    func show(_ blocks: [MarkdownBlock]) {
        self.blocks = blocks
        compose()
        redraw()
    }

    // MARK: Layout

    private func compose() {
        let before = rows.count
        marks.removeAll(keepingCapacity: true); spans.removeAll(keepingCapacity: true); attrs = [Attr(color: theme.fg)]; rows.removeAll(keepingCapacity: true)
        grounds.removeAll(); pictures.removeAll(); spots.removeAll(); links.removeAll(); anchors.removeAll(); slugs.removeAll()
        laidOutW = viewW
        guard viewW > 0, atlas != nil else { contentH = 0; return }
        let had = before
        Trace.mark("page compose \(blocks.count) blocks")
        // No wider than reads well: some ninety characters of the text's size.
        let width = max(Int(240 * scale), min(viewW - 2 * margin - ScrollBar.reach(scale), Int(textSize * 55)))
        var y = Int(18 * scale)
        flow(blocks, x: margin, width: width, y: &y, tone: 0xFF, depth: 0)
        contentH = y + Int(40 * scale)
        rows.sort { $0.y != $1.y ? $0.y < $1.y : $0.x < $1.x }   // as they are read: down the page, along a table's row
        if rows.count != had { anchor = nil; head = nil }      // (the same rows set again — code coloured anew — keep what is selected)
        clampScroll()
    }

    private func attr(_ a: Attr) -> Int32 {
        if let i = attrs.lastIndex(of: a) { return Int32(i) }
        attrs.append(a)
        return Int32(attrs.count - 1)
    }

    private func piece(_ text: String, _ font: CTFont, _ a: Attr, ligatures: Bool = true) -> NSAttributedString {
        var attributes: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font, Self.mark: NSNumber(value: attr(a))]
        if !ligatures { attributes[NSAttributedString.Key(kCTLigatureAttributeName as String)] = 0 }   // (code joins its punctuation only when the editor does)
        return NSAttributedString(string: text, attributes: attributes)
    }

    /// Markdown's pieces as text to typeset: prose in the system's font at `size`, code in the editor's.
    private func text(_ pieces: [MarkdownInline], size: CGFloat, tone: UInt32, bold: Bool = false) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for piece in pieces {
            var a = Attr(color: tinted(theme.fg, tone), code: piece.code, strike: piece.strike)
            if let link = piece.link {
                a.color = tinted(theme.link, tone)
                a.link = links.firstIndex(of: link) ?? { links.append(link); return links.count - 1 }()
            }
            let heavy = piece.bold || bold
            let font = piece.code ? codeFont((size * codeSize / textSize).rounded(), style: (heavy ? Kind.bold : 0) | (piece.italic ? Kind.italic : 0))
                : proseFont(size, bold: heavy, italic: piece.italic)
            // Code in a line stands a little off its neighbours: its ground is wider than its letters.
            if piece.code {
                var air = a
                air.code = false
                if out.length > 0 { out.append(self.piece("\u{2009}", proseFont(size), air)) }
                out.append(self.piece(piece.text, font, a, ligatures: Settings.ligatures))
                out.append(self.piece("\u{2009}", proseFont(size), air))
            } else { out.append(self.piece(piece.image ? "🖼 " + piece.text : piece.text, font, a)) }
        }
        return out
    }

    /// A line of code, coloured and styled as the editor does that line of the file: the same kinds, the same theme,
    /// the same font. (`text` is the line without what stands before the code in the file — the block's indent, a
    /// quote's mark.)
    private func code(_ text: String, fileLine: Int, tone: UInt32) -> NSAttributedString {
        let units = Array(text.utf16), plain = Attr(color: tinted(theme.fg, tone))
        func whole() -> NSAttributedString { piece(text.replacingOccurrences(of: "\t", with: "    "), codeFont(codeSize), plain, ligatures: Settings.ligatures) }
        guard let editor = owner?.editor, fileLine < editor.buffer.lines.count else { return whole() }
        let raw = editor.buffer.lines[fileLine], kinds = editor.kinds(ofLine: fileLine), skipped = raw.count - units.count
        guard skipped >= 0, kinds.count == raw.count, Array(raw[skipped...]) == units else { return whole() }
        let out = NSMutableAttributedString()
        var from = 0
        while from < units.count {   // a run of one kind at a time
            var to = from + 1
            while to < units.count, kinds[skipped + to] == kinds[skipped + from] { to += 1 }
            let kind = Int(kinds[skipped + from])
            let run = String(decoding: units[from..<to], as: UTF16.self).replacingOccurrences(of: "\t", with: "    ")
            out.append(piece(run, codeFont(codeSize, style: Kind.styles[kind]), Attr(color: tinted(theme.kinds[kind], tone)), ligatures: Settings.ligatures))
            from = to
        }
        return out
    }

    /// A typeset line put on the page as a row: its glyphs where CoreText stood them, its stretches of one attribute.
    private func place(_ line: CTLine, of text: NSString, whole: Bool = false, x: Int, y: Int, box: (h: Int, baseline: Int), size: CGFloat) {
        let firstMark = marks.count, firstSpan = spans.count
        for run in (CTLineGetGlyphRuns(line) as? [CTRun]) ?? [] {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            let attributes = CTRunGetAttributes(run) as NSDictionary
            let index = (attributes[Self.mark] as? NSNumber)?.int32Value ?? 0
            guard let font = attributes[kCTFontAttributeName as String] else { continue }
            let fontIndex = prose.index(of: font as! CTFont)
            var glyphs = [CGGlyph](repeating: 0, count: count), places = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &places)
            for k in 0..<count { marks.append(Mark(x: Float(places[k].x), font: fontIndex, glyph: glyphs[k], attr: index)) }
            let wide = CTRunGetTypographicBounds(run, CFRange(location: 0, length: count), nil, nil, nil)
            let left = Int(places[0].x.rounded()), w = Int(wide.rounded())
            if let last = spans.last, spans.count > firstSpan, last.attr == index, abs(last.x + last.w - left) <= 1 { spans[spans.count - 1].w = left + w - last.x }
            else { spans.append(Span(x: left, w: w, attr: index)) }
        }
        let set = CTLineGetStringRange(line)
        let range = whole ? NSRange(location: 0, length: text.length) : NSRange(location: min(set.location, text.length), length: min(set.length, max(0, text.length - set.location)))
        rows.append(Row(x: x, y: y, h: box.h, baseline: box.baseline, size: size, marks: firstMark..<marks.count, spans: firstSpan..<spans.count,
                        line: line, string: text, range: range))
        for span in spans[firstSpan...] where attrs[Int(span.attr)].link >= 0 {
            spots.append(Spot(x: x + span.x, y: y, w: span.w, h: box.h, link: attrs[Int(span.attr)].link))
        }
    }

    /// Text set in rows from `y` down, broken to `width` — at words, or for code anywhere — which it moves past them.
    private func set(_ text: NSAttributedString, x: Int, width: Int, y: inout Int, box: (h: Int, baseline: Int), size: CGFloat, anywhere: Bool = false) {
        guard text.length > 0 else { y += box.h; return }
        let setter = CTTypesetterCreateWithAttributedString(text)
        let whole = text.string as NSString   // one object for all its lines: wrapped lines of one text are told by it
        var from = 0
        while from < text.length {
            let fits = anywhere ? CTTypesetterSuggestClusterBreak(setter, from, Double(width)) : CTTypesetterSuggestLineBreak(setter, from, Double(width))
            let count = max(1, fits)
            place(CTTypesetterCreateLine(setter, CFRange(location: from, length: count)), of: whole, x: x, y: y, box: box, size: size)
            y += box.h
            from += count
        }
    }

    private func width(of line: CTLine) -> Int {
        Int((CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line)).rounded(.up))
    }

    private static func slug(_ text: String) -> String {
        String(text.lowercased().compactMap { c -> Character? in c == " " ? "-" : c.isLetter || c.isNumber || c == "-" || c == "_" ? c : nil })
    }

    private func flow(_ blocks: [MarkdownBlock], x: Int, width: Int, y: inout Int, tone: UInt32, depth: Int, tight: Bool = false) {
        let body = lineBox(proseFont(textSize), spacing: 1.32)
        for (n, block) in blocks.enumerated() {
            if n > 0 { y += tight ? gap / 3 : gap }
            anchors.append((block.line, y))
            switch block {
            case .heading(let level, let content, _):
                if n > 0 { y += gap * 2 / 3 }
                slugs[Self.slug(content.map(\.text).joined())] = y
                let size = (textSize * Self.factors[level]).rounded()
                set(text(content, size: size, tone: level == 6 ? min(tone, 0x99) : tone, bold: true), x: x, width: width, y: &y,
                    box: lineBox(proseFont(size, bold: true), spacing: 1.2), size: size)
                if level <= 2 {   // the two largest stand on a line, as on GitHub
                    y += Int(5 * scale)
                    grounds.append(Ground(x: x, y: y, w: width, h: hair, color: line))
                    y += hair
                }
            case .paragraph(let content, _):
                set(text(content, size: textSize, tone: tone), x: x, width: width, y: &y, box: body, size: textSize)
            case .code(_, let lines, let at):
                let pad = Int(10 * scale), top = y
                y += pad
                // Its lines in the file: after the fence that opens it, or from its first line when it is only indented.
                let source = owner?.editor.buffer.lines
                let opener = source.flatMap { at < $0.count ? String(decoding: $0[at], as: UTF16.self).trimmingCharacters(in: .whitespaces) : nil } ?? ""
                let first = opener.hasPrefix("```") || opener.hasPrefix("~~~") || opener == "---" ? at + 1 : at
                let box = lineBox(codeFont(codeSize), spacing: CGFloat(Settings.lineSpacing))
                for (k, line) in lines.enumerated() {
                    set(code(line, fileLine: first + k, tone: tone), x: x + pad, width: width - 2 * pad, y: &y, box: box, size: codeSize, anywhere: true)
                }
                if lines.isEmpty { y += box.h }
                y += pad
                grounds.append(Ground(x: x, y: top, w: width, h: y - top, color: band, round: true))
            case .quote(let inner, _):
                let top = y, inset = Int(14 * scale)
                flow(inner, x: x + inset, width: width - inset, y: &y, tone: min(tone, 0xA6), depth: depth)
                grounds.append(Ground(x: x, y: top, w: max(3, Int(3 * scale)), h: y - top, color: tinted(theme.fg, 0x40)))
            case .list(let ordered, let start, let items, _):
                let font = proseFont(textSize), dim = Attr(color: tinted(theme.fg, min(tone, 0x99)))
                // As wide as the widest mark it has: the last number, a bullet, a task's box.
                let widest = CTLineCreateWithAttributedString(piece(ordered ? "\(start + items.count - 1)." : items.contains { $0.task != nil } ? "☑" : "•", font, dim))
                let markW = self.width(of: widest) + Int(7 * scale)
                for (k, item) in items.enumerated() {
                    if k > 0 { y += gap / 3 }
                    let mark = item.task.map { $0 ? "☑" : "☐" } ?? (ordered ? "\(start + k)." : ["•", "◦", "▪"][depth % 3])
                    let set = CTLineCreateWithAttributedString(piece(mark, font, item.task == nil ? dim : Attr(color: tinted(theme.fg, tone))))
                    // Numbers are set to their dots; a bullet or a box stands at the left.
                    place(set, of: mark as NSString, x: x + (ordered ? markW - Int(7 * scale) - self.width(of: set) : 0), y: y, box: body, size: textSize)
                    let top = y
                    flow(item.blocks, x: x + markW, width: width - markW, y: &y, tone: item.task == true ? min(tone, 0x99) : tone, depth: depth + 1, tight: true)
                    if y == top { y += body.h }   // an item with nothing in it still takes its line
                }
            case .rule:
                y += gap / 2
                grounds.append(Ground(x: x, y: y, w: width, h: max(2, Int(scale)), color: line))
                y += max(2, Int(scale)) + gap / 2
            case .table(let header, let alignment, let body, _):
                table(header, alignment, body, x: x, width: width, y: &y, tone: tone)
            case .image(let alt, let path, _):
                picture(alt, path, x: x, width: width, y: &y, tone: tone)
            }
        }
    }

    /// A table as the CSV table is set (`TableLook`): the names on a band, hairlines between the cells, a cell's text
    /// cut to its column with an ellipsis. Columns are as wide as what they hold, narrowed alike when the page is narrower.
    private func table(_ header: [[MarkdownInline]], _ alignment: [MarkdownAlignment], _ body: [[[MarkdownInline]]], x: Int, width: Int, y: inout Int, tone: UInt32) {
        let font = proseFont(textSize), natural = lineBox(font, spacing: 1)
        let look = TableLook(scale: scale, cellH: natural.h, theme: theme), pad = look.pad, hair = look.hair, columns = alignment.count
        guard columns > 0 else { return }
        let all = [header.map { text($0, size: textSize, tone: tone, bold: true) }] + body.map { $0.map { text($0, size: textSize, tone: tone) } }
        var lines = all.map { $0.map { CTLineCreateWithAttributedString($0) } }
        var wide = [Int](repeating: Int(24 * scale), count: columns)
        let most = Int(420 * scale)
        for row in lines { for (k, line) in row.enumerated() where k < columns { wide[k] = max(wide[k], min(self.width(of: line), most)) } }
        let room = max(columns * Int(30 * scale), width - columns * 2 * pad), total = wide.reduce(0, +)
        if total > room { wide = wide.map { max(Int(24 * scale), $0 * room / total) } }
        var edges = [x]
        for w in wide { edges.append(edges.last! + w + 2 * pad) }
        let top = y, right = edges.last!
        grounds.append(Ground(x: x, y: y, w: right - x, h: look.headH, color: look.band))
        for r in lines.indices {
            let rowH = r == 0 ? look.headH : look.rowH
            for k in lines[r].indices where k < columns {
                if self.width(of: lines[r][k]) > wide[k] {   // cut to the column, an ellipsis at its end
                    let ellipsis = CTLineCreateWithAttributedString(piece("…", font, Attr(color: tinted(theme.fg, tone))))
                    lines[r][k] = CTLineCreateTruncatedLine(lines[r][k], Double(wide[k]), .end, ellipsis) ?? lines[r][k]
                }
                let free = max(0, wide[k] - self.width(of: lines[r][k]))
                let shift = alignment[k] == .right ? free : alignment[k] == .center ? free / 2 : 0
                place(lines[r][k], of: all[r][k].string as NSString, whole: true, x: edges[k] + pad + shift, y: y + (rowH - natural.h) / 2, box: natural, size: textSize)
            }
            y += rowH
            grounds.append(Ground(x: x, y: y - hair, w: right - x, h: hair, color: r == 0 ? look.headRule : look.rule))
        }
        grounds.append(Ground(x: x, y: top, w: right - x, h: hair, color: look.rule))
        for edge in edges { grounds.append(Ground(x: min(edge, right - hair), y: top, w: hair, h: y - top, color: look.rule)) }
    }

    // MARK: Pictures

    private static var sizes = [URL: NSSize?]()   // a picture's own size, in points; nil in it — no picture there
    private var textures = [String: MTLTexture]()
    private var loading = Set<String>()

    private func resolve(_ path: String) -> URL? {
        guard !path.contains("://"), let folder else { return nil }
        let plain = path.split(separator: "#").first.map(String.init) ?? path
        let decoded = plain.removingPercentEncoding ?? plain
        return (decoded.hasPrefix("/") ? URL(fileURLWithPath: decoded) : folder.appendingPathComponent(decoded)).standardizedFileURL
    }

    /// A picture from beside the file, at its own size or narrowed to the page. One that is not there — or is on the
    /// web, which the page does not go to — is its alt text.
    private func picture(_ alt: String, _ path: String, x: Int, width: Int, y: inout Int, tone: UInt32) {
        var size: NSSize?
        if let url = resolve(path) {
            if let known = Self.sizes[url] { size = known }
            else {
                size = NSImage(contentsOf: url).map(\.size)
                if let s = size, s.width < 1 || s.height < 1 { size = nil }
                Self.sizes[url] = .some(size)
            }
            if let size {
                let w = min(Int(size.width * scale), width), h = max(1, Int(size.height * CGFloat(w) / size.width))
                pictures.append(Picture(x: x, y: y, w: w, h: h, url: url))
                y += h
                return
            }
        }
        let index = links.firstIndex(of: path) ?? { links.append(path); return links.count - 1 }()
        set(piece("🖼 " + (alt.isEmpty ? path : alt), proseFont(textSize), Attr(color: tinted(theme.link, min(tone, 0xB3)), link: index)), x: x, width: width, y: &y,
            box: lineBox(proseFont(textSize), spacing: 1.32), size: textSize)
    }

    /// The picture at the size it is shown, as a texture; nil while it is being read — off the main thread, and the
    /// page is drawn again when it is there.
    private func texture(_ picture: Picture) -> MTLTexture? {
        let key = "\(picture.url.path)|\(picture.w)|\(picture.h)"
        if let found = textures[key] { return found }
        guard loading.insert(key).inserted else { return nil }
        let url = picture.url, w = picture.w, h = picture.h
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var pixels = [UInt8](repeating: 0, count: w * h * 4)
            let drawn: Bool = pixels.withUnsafeMutableBytes { raw in
                guard let image = NSImage(contentsOf: url), let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                      let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
                context.interpolationQuality = .high
                context.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, drawn else { return }
                    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
                    guard let made = GPU.device.makeTexture(descriptor: d) else { return }
                    pixels.withUnsafeBytes { made.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: w * 4) }
                    if self.textures.count > 24 { self.textures.removeAll() }   // (sizes left behind by a window dragged wider)
                    self.textures[key] = made
                    self.loading.remove(key)
                    self.redraw()
                }
            }
        }
        return nil
    }

    // MARK: What is drawn

    private func clampScroll() { scrollY = min(max(scrollY, 0), max(0, contentH - viewH)) }

    private var thumb: (at: Int, length: Int)? { ScrollBar.thumb(content: contentH, room: viewH, offset: scrollY, origin: 0, scale: scale) }
    private var bar = ScrollBar()

    override func build() {
        inst.removeAll(keepingCapacity: true)
        batches.removeAll(keepingCapacity: true)
        guard atlas != nil, viewW > 0 else { return }
        if laidOutW != viewW { compose() }
        clampScroll()
        let top = scrollY, bottom = scrollY + viewH
        func rect(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ color: UInt32) {
            guard w > 0, h > 0 else { return }
            inst.append(Instance(x: Float(x), y: Float(y - top), w: Float(w), h: Float(h), u: -1, v: 0, color: color))
        }
        for g in grounds where g.y < bottom && g.y + g.h > top {
            if g.round { inst.append(contentsOf: smoothFill(g.x, g.y - top, g.w, g.h, Int(6 * scale), g.color)) }
            else { rect(g.x, g.y, g.w, g.h, g.color) }
        }
        // The rows in sight: they are in the order of their tops, the tallest a large heading.
        var first = 0, hi = rows.count
        while first < hi {
            let mid = (first + hi) / 2
            if rows[mid].y < top - Int(80 * scale) { first = mid + 1 } else { hi = mid }
        }
        var glyphs = [Instance]()
        var n = first
        while n < rows.count, rows[n].y < bottom {
            let r = rows[n], base = r.y - top + r.baseline
            if let chosen, n >= chosen.lowerBound.row, n <= chosen.upperBound.row {
                let from = n == chosen.lowerBound.row ? offset(r, chosen.lowerBound.index) : 0
                let to = n == chosen.upperBound.row ? offset(r, chosen.upperBound.index) : max(width(of: r.line), Int(r.size / 3))   // (an empty line chosen through still shows)
                if to > from { inst.append(Instance(x: Float(r.x + from), y: Float(r.y - top), w: Float(to - from), h: Float(r.h), u: -1, v: 0, color: theme.selection)) }
            }
            n += 1
            for span in spans[r.spans] {
                let a = attrs[Int(span.attr)], thick = max(1, Int((r.size / 14).rounded()))
                if a.code {   // code in a line: a ground no taller than its letters, so two lines of it do not run together
                    let up = Int((r.size * 0.92).rounded()), down = Int((r.size * 0.3).rounded()), side = Int(2 * scale)
                    inst.append(contentsOf: roundedFill(r.x + span.x - side, base - up - Int(scale), span.w + 2 * side, up + down + 2 * Int(scale), band, scale: scale))
                }
                if a.link >= 0 { glyphs.append(Instance(x: Float(r.x + span.x), y: Float(base + max(2, Int(r.size * 0.12))), w: Float(span.w), h: Float(thick), u: -1, v: 0, color: a.color)) }
                if a.strike { glyphs.append(Instance(x: Float(r.x + span.x), y: Float(base - Int(r.size * 0.28)), w: Float(span.w), h: Float(thick), u: -1, v: 0, color: a.color)) }
            }
            for mark in marks[r.marks] {
                guard let slot = prose.slot(font: mark.font, glyph: mark.glyph) else { continue }
                glyphs.append(Instance(x: (Float(r.x) + mark.x).rounded() + slot.dx, y: Float(base) + slot.dy, w: slot.w, h: slot.h, u: slot.u, v: slot.v,
                                       color: slot.picture ? 0xFFFF_FFFF : attrs[Int(mark.attr)].color, pad: slot.picture ? 1 : 0))
            }
        }
        // The grounds and the text, from the page's atlas; then the pictures, each from its own texture.
        inst.append(contentsOf: glyphs)
        batches.append(GPU.Batch(count: inst.count, atlas: prose.texture, pictures: prose.pictures))
        for p in pictures where p.y < bottom && p.y + p.h > top {
            if let made = texture(p) {
                inst.append(Instance(x: Float(p.x), y: Float(p.y - top), w: Float(p.w), h: Float(p.h), u: 0, v: 0, color: 0xFFFF_FFFF, pad: 1))
                batches.append(GPU.Batch(count: 1, atlas: atlas.texture, pictures: made))
            } else {   // not read yet: its place is kept
                inst.append(Instance(x: Float(p.x), y: Float(p.y - top), w: Float(p.w), h: Float(p.h), u: -1, v: 0, color: band))
                batches.append(GPU.Batch(count: 1, atlas: atlas.texture, pictures: atlas.pictures))
            }
        }
        if let thumb {
            let fill = bar.fill(edge: viewW, thumb: thumb, ink: theme.fg, scale: scale)
            inst.append(contentsOf: fill)
            batches.append(GPU.Batch(count: fill.count, atlas: atlas.texture, pictures: atlas.pictures))
        }
    }

    // MARK: Moving about

    func reveal(line: Int) {
        if laidOutW != viewW { compose() }
        guard let found = anchors.last(where: { $0.line <= line }) ?? anchors.first else { return }
        scrollY = found.y - Int(12 * scale)
        clampScroll()
        redraw()
    }

    private func scroll(by dy: Int) {
        scrollY += dy
        clampScroll()
        drawWithScreen()
    }

    private var wheel = WheelAxis()
    override func scrollWheel(with event: NSEvent) {
        let dy = wheel.deltas(of: event).dy
        scroll(by: -Int((dy * (event.hasPreciseScrollingDeltas ? scale : CGFloat(ch))).rounded()))
    }

    // View > Zoom In and Out, with the page shown, are of the page's text.
    @objc func zoomIn(_ sender: Any?) { Settings.pageSize += 1 }
    @objc func zoomOut(_ sender: Any?) { Settings.pageSize -= 1 }
    @objc func zoomReset(_ sender: Any?) { Settings.pageSize = 15 }

    override func keyDown(with event: NSEvent) { interpretKeyEvents([event]) }
    override func moveUp(_ sender: Any?) { scroll(by: -ch) }
    override func moveDown(_ sender: Any?) { scroll(by: ch) }
    override func pageUp(_ sender: Any?) { scroll(by: -(viewH - 2 * ch)) }
    override func pageDown(_ sender: Any?) { scroll(by: viewH - 2 * ch) }
    override func scrollPageUp(_ sender: Any?) { pageUp(sender) }
    override func scrollPageDown(_ sender: Any?) { pageDown(sender) }
    override func moveToBeginningOfDocument(_ sender: Any?) { scroll(by: -contentH) }
    override func moveToEndOfDocument(_ sender: Any?) { scroll(by: contentH) }
    override func scrollToBeginningOfDocument(_ sender: Any?) { scroll(by: -contentH) }
    override func scrollToEndOfDocument(_ sender: Any?) { scroll(by: contentH) }
    override func insertText(_ insertString: Any) {
        if insertString as? String == " " { pageDown(nil) } else { NSSound.beep() }   // the page is for reading: the text is changed in the editor
    }
    override func insertNewline(_ sender: Any?) { NSSound.beep() }
    override func deleteBackward(_ sender: Any?) { NSSound.beep() }

    // MARK: Selecting

    private var anchor: Place?, head: Place?
    private var chosen: ClosedRange<Place>? {
        guard let anchor, let head, anchor != head, anchor.row < rows.count, head.row < rows.count else { return nil }
        return min(anchor, head)...max(anchor, head)
    }

    /// Where in a row a character of its string stands, from the row's left.
    private func offset(_ r: Row, _ index: Int) -> Int {
        if index <= r.range.location { return 0 }
        if index >= NSMaxRange(r.range) { return width(of: r.line) }
        return Int(CTLineGetOffsetForStringIndex(r.line, index, nil).rounded())
    }

    /// The place in the text nearest a point of the view: the row it is in or closest to, the character under it there.
    private func place(at p: (x: Int, y: Int)) -> Place? {
        guard !rows.isEmpty else { return nil }
        let y = p.y + scrollY
        var best = 0, score = Int.max
        for (n, r) in rows.enumerated() where r.y < y + viewH && r.y + r.h > y - viewH {
            let dy = y < r.y ? r.y - y : y >= r.y + r.h ? y - (r.y + r.h) + 1 : 0
            let right = r.x + max(width(of: r.line), 1)
            let dx = p.x < r.x ? r.x - p.x : p.x > right ? p.x - right : 0
            if dy * 4096 + dx < score { score = dy * 4096 + dx; best = n }
        }
        let r = rows[best]
        var index = CTLineGetStringIndexForPosition(r.line, CGPoint(x: CGFloat(p.x - r.x), y: 0))
        if index == kCFNotFound { index = r.range.location }
        return Place(row: best, index: min(max(index, r.range.location), NSMaxRange(r.range)))
    }

    /// What is selected, as text: a paragraph's wrapped lines run on, a table's cells are tabs apart, blocks are lines apart.
    var selectedText: String {
        guard let chosen else { return "" }
        var out = ""
        for n in chosen.lowerBound.row...chosen.upperBound.row {
            let r = rows[n]
            let from = n == chosen.lowerBound.row ? max(chosen.lowerBound.index, r.range.location) : r.range.location
            let to = n == chosen.upperBound.row ? min(chosen.upperBound.index, NSMaxRange(r.range)) : NSMaxRange(r.range)
            if n > chosen.lowerBound.row {
                let above = rows[n - 1]
                if above.string === r.string, NSMaxRange(above.range) == r.range.location {}   // the same text, wrapped: no break of its own
                else if above.y < r.y + r.h, r.y < above.y + above.h { out += "\t" }           // side by side: a table's cells, a list's mark
                else { out += r.y - (above.y + above.h) > r.h / 2 ? "\n\n" : "\n" }
            }
            if to > from { out += r.string.substring(with: NSRange(location: from, length: to - from)) }
        }
        return out.replacingOccurrences(of: "\u{2009}", with: "")   // (the air set round code in a line is the page's, not the text's)
    }

    @objc func copy(_ sender: Any?) {
        let text = selectedText
        guard !text.isEmpty else { NSSound.beep(); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    override func selectAll(_ sender: Any?) {
        guard let last = rows.last else { return }
        anchor = Place(row: 0, index: rows[0].range.location)
        head = Place(row: rows.count - 1, index: NSMaxRange(last.range))
        redraw()
    }

    override func cancelOperation(_ sender: Any?) { anchor = nil; head = nil; redraw() }

    /// A double click: the word there; a triple one: the row.
    private func select(around at: Place, wholeRow: Bool) {
        let r = rows[at.row]
        var from = at.index, to = at.index
        if wholeRow { from = r.range.location; to = NSMaxRange(r.range) }
        else {
            func word(_ i: Int) -> Bool {
                guard i >= r.range.location, i < NSMaxRange(r.range), let scalar = Unicode.Scalar(r.string.character(at: i)) else { return i >= r.range.location && i < NSMaxRange(r.range) }
                return CharacterSet.alphanumerics.contains(scalar) || scalar == "_"
            }
            while word(from - 1) { from -= 1 }
            while word(to) { to += 1 }
            if to == from, to < NSMaxRange(r.range) { to += 1 }
        }
        anchor = Place(row: at.row, index: from)
        head = Place(row: at.row, index: to)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(withTitle: String(localized: .actionCopy), action: #selector(copy(_:)), keyEquivalent: "").isEnabled = chosen != nil
        menu.items.forEach { $0.target = self }
        return menu
    }

    // MARK: The mouse

    private func point(_ event: NSEvent) -> (x: Int, y: Int) {
        let p = convert(event.locationInWindow, from: nil)
        return (Int(p.x * scale), Int(p.y * scale))
    }

    private func link(at p: (x: Int, y: Int)) -> Int? {
        let y = p.y + scrollY
        return spots.first { p.x >= $0.x && p.x < $0.x + $0.w && y >= $0.y && y < $0.y + $0.h }?.link
    }

    private func overBar(_ p: (x: Int, y: Int)) -> Bool { thumb != nil && p.x >= viewW - ScrollBar.reach(scale) }
    private var pressed: Int?
    private var dragged = false

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = point(event)
        pressed = nil
        dragged = false
        if overBar(p), let thumb { bar.take(pointer: p.y, thumb: thumb); dragBar(p); return }
        pressed = link(at: p)
        guard let at = place(at: p) else { return }
        if event.clickCount >= 2 { select(around: at, wholeRow: event.clickCount >= 3); pressed = nil }
        else if event.modifierFlags.contains(.shift), anchor != nil { head = at; pressed = nil }
        else { anchor = at; head = at }
        redraw()
    }

    private func dragBar(_ p: (x: Int, y: Int)) {
        guard let thumb, let to = bar.offset(pointer: p.y, thumb: thumb.length, content: contentH, room: viewH, origin: 0) else { return }
        scrollY = to
        clampScroll()
        redraw()
    }

    override func mouseDragged(with event: NSEvent) {
        let p = point(event)
        if bar.grab != nil { dragBar(p); return }
        guard anchor != nil else { return }
        dragged = true
        // Dragged past the top or the foot, the page follows the pointer.
        if p.y < 0 { scrollY += p.y } else if p.y > viewH { scrollY += p.y - viewH }
        clampScroll()
        if let at = place(at: p) { head = at }
        redraw()
    }

    override func mouseUp(with event: NSEvent) {
        if bar.grab != nil { bar.grab = nil; redraw(); return }
        if let pressed, !dragged, link(at: point(event)) == pressed { follow(links[pressed]) }   // a click on a link, not a selection begun on it
        pressed = nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let p = point(event), over = overBar(p)
        if over != bar.hover { bar.hover = over; redraw() }
        (over ? NSCursor.arrow : link(at: p) != nil ? NSCursor.pointingHand : NSCursor.iBeam).set()
    }

    override func mouseExited(with event: NSEvent) {
        if bar.hover { bar.hover = false; redraw() }
    }

    /// A link followed: a heading of this page, a page of the web, or a file — which the window opens.
    private func follow(_ link: String) {
        if link.hasPrefix("#") {
            if let y = slugs[String(link.dropFirst()).lowercased()] { scrollY = y - Int(12 * scale); clampScroll(); redraw() }
            opened = link
            return
        }
        if ["http://", "https://", "mailto:"].contains(where: link.hasPrefix) {
            opened = link
            if let url = URL(string: link), !EditorView.debugging { NSWorkspace.shared.open(url) }   // (a debug run opens no browser)
            return
        }
        guard let url = resolve(link) else { NSSound.beep(); return }
        opened = url.path
        owner?.onOpen?(url)
    }

    // MARK: Debug

    func debugScroll(toLine line: Int) { reveal(line: line) }
    /// Debug: what a frame costs to build — scrolled through the page, a screen at a time.
    func debugBench() -> String {
        var worst = 0.0, total = 0.0, frames = 0
        let was = scrollY
        var y = 0
        while y < max(1, contentH - viewH) {
            scrollY = y
            let t = CFAbsoluteTimeGetCurrent()
            build()
            let ms = (CFAbsoluteTimeGetCurrent() - t) * 1000
            worst = max(worst, ms); total += ms; frames += 1
            y += max(1, viewH / 7)
        }
        scrollY = was
        let t = CFAbsoluteTimeGetCurrent()
        compose()
        let composed = (CFAbsoluteTimeGetCurrent() - t) * 1000
        let t2 = CFAbsoluteTimeGetCurrent()
        owner?.changed()
        let parsed = (CFAbsoluteTimeGetCurrent() - t2) * 1000 - composed
        return String(format: "%d frames, mean %.2f ms, worst %.2f ms, %d instances, compose %.1f ms, parse %.1f ms", frames, total / Double(max(frames, 1)), worst, inst.count, composed, parsed)
    }

    /// Debug: from a character of one row to a character of another (rows as they are read, from 1), selected.
    func debugSelect(_ a: (row: Int, index: Int), _ b: (row: Int, index: Int)) {
        if laidOutW != viewW { compose() }
        guard rows.indices.contains(a.row), rows.indices.contains(b.row) else { return }
        anchor = Place(row: a.row, index: rows[a.row].range.location + a.index)
        head = Place(row: b.row, index: min(rows[b.row].range.location + b.index, NSMaxRange(rows[b.row].range)))
        redraw()
    }

    func debugFollow(_ n: Int) { if links.indices.contains(n) { follow(links[n]) } }

    var summary: String {
        if laidOutW != viewW { compose() }
        func name(_ b: MarkdownBlock) -> String {
            switch b {
            case .heading(let level, let text, _): return "h\(level) \(text.map(\.text).joined())"
            case .paragraph(let text, _): return "p \(text.map(\.text).joined().prefix(24))"
            case .code(let language, let lines, _): return "code\(language.isEmpty ? "" : " " + language) \(lines.count)"
            case .quote(let inner, _): return "quote \(inner.count)"
            case .list(let ordered, _, let items, _): return "\(ordered ? "ol" : "ul") \(items.count)"
            case .rule: return "rule"
            case .table(let header, _, let body, _): return "table \(header.count)x\(body.count)"
            case .image(let alt, _, _): return "image \(alt)"
            }
        }
        let bench = ProcessInfo.processInfo.environment["MODEST_PAGE_BENCH"] != nil ? " [build: " + debugBench() + " | again: " + debugBench() + "]" : ""
        return "\(blocks.count) blocks, \(rows.count) rows, text \(Int(Settings.pageSize)) pt\(bench), \(pictures.count) pictures, \(links.count) links, height \(contentH), top \(scrollY)"
            + (opened.isEmpty ? "" : ", opened \(opened)") + (chosen == nil ? "" : ", selected \(selectedText.debugDescription)") + " | " + blocks.prefix(12).map(name).joined(separator: " | ")
    }
}
