import AppKit

/// Descriptors made from the file's bytes are private to the preview. Never register the font,
/// even for this process: another file or the editor may use the same PostScript name.
enum FontFile {
    static let extensions = ["ttf", "otf", "ttc", "otc", "woff", "woff2"]
    static func handles(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }

    // CTFontDescriptor is immutable but lacks a Sendable annotation.
    struct Face: @unchecked Sendable {
        let descriptor: CTFontDescriptor
        let name: String
    }

    static func read(_ url: URL) -> [Face] {
        guard let data = try? DocumentFile.read(url, limit: 128 << 20),
              let descriptors = CTFontManagerCreateFontDescriptorsFromData(data as CFData) as? [CTFontDescriptor] else { return [] }
        return descriptors.map { descriptor in
            let name = CTFontDescriptorCopyAttribute(descriptor, kCTFontDisplayNameAttribute) as? String
                ?? CTFontCopyFullName(CTFontCreateWithFontDescriptor(descriptor, 12, nil)) as String
            return Face(descriptor: descriptor, name: name)
        }
    }

    /// The first Unicode scalar for each glyph. A surrogate pair maps to a single glyph.
    static func codePoints(_ face: Face) -> [CGGlyph: UInt32] {
        let font = CTFontCreateWithFontDescriptor(face.descriptor, 12, nil)
        let set = CTFontCopyCharacterSet(font) as CharacterSet
        var result = [CGGlyph: UInt32]()
        for plane: UInt32 in 0...16 where set.hasMember(inPlane: UInt8(plane)) {
            for value in (plane << 16)..<((plane + 1) << 16) {
                guard let scalar = Unicode.Scalar(value), set.contains(scalar) else { continue }
                let units = Array(scalar.utf16)
                var glyphs = [CGGlyph](repeating: 0, count: units.count)
                CTFontGetGlyphsForCharacters(font, units, &glyphs, units.count)
                let glyph = glyphs[0]
                if glyph != 0, result[glyph] == nil { result[glyph] = value }
            }
        }
        return result
    }

    struct Weight {
        static let tag = NSNumber(value: 0x77676874)   // wght
        let values: [Double]
        let current: Double

        init?(_ font: CTFont) {
            guard let axes = CTFontCopyVariationAxes(font) as? [[String: Any]],
                  let axis = axes.first(where: { $0[kCTFontVariationAxisIdentifierKey as String] as? NSNumber == Self.tag }),
                  let low = axis[kCTFontVariationAxisMinimumValueKey as String] as? Double,
                  let high = axis[kCTFontVariationAxisMaximumValueKey as String] as? Double, low < high,
                  let standard = axis[kCTFontVariationAxisDefaultValueKey as String] as? Double else { return nil }
            let actual = (CTFontCopyVariation(font) as? [NSNumber: Double])?[Self.tag] ?? standard
            current = actual
            let stops = stride(from: 100.0, through: 1000, by: 100).filter { (low...high).contains($0) }
            values = Set(stops + [low, high, standard, actual]).sorted()
        }
    }
}

@MainActor final class FontCanvas: VerticalCanvas, NSTextFieldDelegate {
    let url: URL
    var onChange: (() -> Void)?
    private(set) var loading = true
    private var faces = [FontFile.Face]()
    private var face = 0
    private var weight: FontFile.Weight?
    private var selectedWeight: Double?
    private var descriptor: CTFontDescriptor?
    private var family = "", style = ""
    private var count = 0
    private var characters = CharacterSet()
    private var grid = false
    private var codes: [CGGlyph: UInt32]?
    private var mapping = false
    private let input = NSTextField()
    var sampleField: NSTextField? { ready && !grid ? input : nil }
    private var sample = ""
    private static let latin = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
    private static let cyrillic = "АБВГДЕЁЖЗИЙКЛМНОПРСТУФХЦЧШЩЪЫЬЭЮЯ"
    private var example: String {
        if supports("The quick brown fox jumps over the lazy dog.") { return "The quick brown fox jumps over the lazy dog." }
        if supports("Съешь ещё этих мягких французских булок.") { return "Съешь ещё этих мягких французских булок." }
        return supported(Self.latin + Self.cyrillic + "0123456789")
    }

    var ready: Bool { descriptor != nil }
    private var nameStatus: String {
        guard ready else { return "" }
        let detail = selectedWeight.map { $0.formatted() } ?? style
        return detail.isEmpty ? family : family + " · " + detail
    }
    var status: String { ready ? nameStatus + " · " + String(localized: .fontGlyphs(count)) : "" }
    var summary: String {
        guard ready else { return loading ? "loading" : "failed" }
        return "\(status) | face \(face + 1)/\(faces.count) | \(grid ? "glyphs" : "specimen") | top \(scrollY) | \(sample)"
    }

    init(url: URL) {
        self.url = url
        super.init()
        input.bezelStyle = .roundedBezel
        input.placeholderString = String(localized: .fontPrompt)
        input.setAccessibilityLabel(input.placeholderString)
        input.usesSingleLineMode = true
        input.isAutomaticTextCompletionEnabled = false
        input.delegate = self
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let faces = FontFile.read(url)
            DispatchQueue.main.async {
                guard let self else { return }
                self.faces = faces
                self.loading = false
                if !faces.isEmpty { self.choose(0) }
                else { self.refresh() }
            }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    private func choose(_ index: Int) {
        codes = nil
        mapping = false
        face = index
        let desc = faces[index].descriptor
        let font = CTFontCreateWithFontDescriptor(desc, 24, nil)
        count = CTFontGetGlyphCount(font)
        family = CTFontCopyFamilyName(font) as String
        if family.hasPrefix(".") { family.removeFirst() }
        style = CTFontCopyName(font, kCTFontStyleNameKey) as String? ?? ""
        weight = FontFile.Weight(font)
        selectedWeight = nil
        characters = CTFontCopyCharacterSet(font) as CharacterSet
        if descriptor == nil { grid = supported(Self.latin + Self.cyrillic).count < 8 }
        descriptor = desc
        refresh(newFace: true)
    }

    private func supports(_ text: String) -> Bool { text.unicodeScalars.allSatisfy(characters.contains) }
    private func supported(_ text: String) -> String { String(text.unicodeScalars.filter(characters.contains)) }

    func controlTextDidChange(_ notification: Notification) {
        let text = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text != sample else { return }
        sample = text
        relayout()
    }

    // MARK: The toolbar menu

    func optionsMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ key: String, _ checked: Bool = false, in parent: NSMenu) {
            let item = parent.addItem(withTitle: title, action: #selector(pick(_:)), keyEquivalent: "")
            item.identifier = NSUserInterfaceItemIdentifier(key)
            item.target = self
            item.state = checked ? .on : .off
        }
        add(String(localized: .fontSpecimen), "specimen", !grid, in: menu)
        add(String(localized: .fontGrid), "glyphs", grid, in: menu)
        if faces.count > 1 || weight != nil { menu.addItem(.separator()) }
        if faces.count > 1 {
            let sub = NSMenu()
            menu.addItem(withTitle: String(localized: .fontFace), action: nil, keyEquivalent: "").submenu = sub
            for (i, face) in faces.enumerated() { add(face.name, "face:\(i + 1)", i == self.face, in: sub) }
        }
        if let weight {
            let sub = NSMenu()
            menu.addItem(withTitle: String(localized: .fontWeight), action: nil, keyEquivalent: "").submenu = sub
            for value in weight.values {
                let key = value.rounded() == value ? String(Int(value)) : String(value)
                add(value.formatted(), "weight:" + key, value == (selectedWeight ?? weight.current), in: sub)
            }
        }
        return menu
    }

    @objc private func pick(_ sender: NSMenuItem) {
        guard let key = sender.identifier?.rawValue else { return }
        switch key {
        case "glyphs", "specimen": grid = key == "glyphs"
        default:
            if key.hasPrefix("face:"), let n = Int(key.dropFirst(5)), faces.indices.contains(n - 1) { choose(n - 1); return }
            guard key.hasPrefix("weight:"), let n = Double(key.dropFirst(7)), let weight, weight.values.contains(n) else { return }
            selectedWeight = n == weight.current ? nil : n
            let original = faces[face].descriptor
            descriptor = selectedWeight == nil ? original : CTFontDescriptorCreateCopyWithVariation(original, FontFile.Weight.tag, n)
        }
        refresh(newFace: key.hasPrefix("weight:"))
    }

    // MARK: Specimen

    // A private atlas keeps different files and variation settings with identical names apart.
    private var prose = ProseAtlas()
    private struct Row {
        let line: CTLine
        let x, baseline, height: Int
        let color: UInt32
    }
    private var rows = [Row]()
    private var ruleY = 0
    private var laidOutW = -1
    private var margin: Int { min(viewW / 16, Int(48 * scale)) }
    private var dim: UInt32 { (theme.fg & 0x00FF_FFFF) | 0x9400_0000 }
    private var hair: UInt32 { (theme.fg & 0x00FF_FFFF) | 0x2200_0000 }

    private func refresh(newFace: Bool = false) {
        if newFace { prose = ProseAtlas() }
        if grid, codes == nil, !mapping {
            mapping = true
            let index = face, source = faces[index]
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let codes = FontFile.codePoints(source)
                DispatchQueue.main.async {
                    guard let self, self.face == index else { return }
                    self.codes = codes
                    self.mapping = false
                    self.redraw()
                }
            }
        }
        relayout()
        onChange?()
    }

    private func relayout() {
        scrollY = 0
        laidOutW = -1
        sizeChanged()
        redraw()
    }

    override func styleChanged(atlasChanged: Bool) { laidOutW = -1 }

    override func sizeChanged() {
        guard viewW > 0 else { return }
        if viewW != laidOutW {
            laidOutW = viewW
            rows.removeAll(keepingCapacity: true)
            ruleY = 0
            if !ready { contentH = 0 }
            else if grid { contentH = 2 * inset + ((count + columns - 1) / columns) * cellH }
            else { compose() }
        }
        clampScroll()
    }

    private func compose() {
        guard let descriptor else { return }
        let width = max(1, viewW - 2 * margin)
        var y = Int(28 * scale)
        func label(_ text: String, _ size: CGFloat, x: Int, baseline: Int) {
            let font = NSFont.systemFont(ofSize: size * scale)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
            rows.append(Row(line: line, x: x, baseline: baseline, height: Int(size * scale * 2), color: dim))
        }
        func set(_ text: String, _ size: CGFloat, numbered: Bool = false) {
            guard !text.isEmpty else { return }
            let font = CTFontCreateWithFontDescriptor(descriptor, size * scale, nil)
            let left = numbered ? Int(48 * scale) : 0
            let attributed = NSAttributedString(string: text, attributes: [.font: font])
            let typesetter = CTTypesetterCreateWithAttributedString(attributed)
            let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)
            let height = Int(max(size * scale * 1.35, ascent + descent + 3 * scale).rounded(.up))
            var start = 0
            while start < attributed.length {
                let length = CTTypesetterSuggestLineBreak(typesetter, start, Double(max(1, width - left)))
                guard length > 0 else { break }
                let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: length))
                let baseline = y + Int((CGFloat(height) + ascent - descent) / 2)
                if numbered && start == 0 { label("\(Int(size)) pt", 11, x: margin, baseline: baseline) }
                rows.append(Row(line: line, x: margin + left, baseline: baseline, height: height, color: theme.fg))
                y += height
                start += length
            }
        }

        let name = supports(family) ? family : supported("AaБб 0123")
        let title = CTFontCreateWithFontDescriptor(descriptor, 56 * scale, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: name, attributes: [.font: title]))
        let natural = CTLineGetTypographicBounds(line, nil, nil, nil)
        set(name, max(22, min(56, 56 * CGFloat(width) / max(1, natural))).rounded(.down))
        if sample.isEmpty {
            y += Int(14 * scale)
            for alphabet in [Self.latin, Self.cyrillic] {
                let letters = supported(alphabet), lower = supported(alphabet.lowercased())
                guard !letters.isEmpty || !lower.isEmpty else { continue }
                set(letters, 22)
                set(lower, 22)
                y += Int(10 * scale)
            }
            set(supported("0123456789   !?@#$%&*()[]{}<>   +−×÷=   «»“”"), 22)
        }
        ruleY = y + Int(22 * scale)
        y = ruleY + Int(14 * scale)
        let text = sample.isEmpty ? example : sample
        if !text.isEmpty && supports(text) {
            for size: CGFloat in [12, 16, 20, 28, 36, 48] {
                set(text, size, numbered: true)
                y += Int(7 * scale)
            }
        } else {
            label(String(localized: .fontUnsupported), 14, x: margin, baseline: y + Int(22 * scale))
            y += Int(36 * scale)
        }
        contentH = y + Int(28 * scale)
    }

    // MARK: Drawing

    override func otherAtlasReset() -> Bool {
        defer { prose.didReset = false }
        return prose.didReset
    }

    private func draw(_ slot: ProseAtlas.Slot, x: Float, y: Float, color: UInt32) {
        inst.append(Instance(x: x.rounded(), y: y.rounded(), w: slot.w, h: slot.h, u: slot.u, v: slot.v,
                             color: slot.picture ? 0xFFFF_FFFF : color, pad: slot.picture ? 1 : 0))
    }

    private func draw(_ line: CTLine, x: Int, baseline: Int, color: UInt32) {
        for run in (CTLineGetGlyphRuns(line) as? [CTRun]) ?? [] {
            let count = CTRunGetGlyphCount(run)
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard count > 0, let font = attributes[kCTFontAttributeName] else { continue }
            let index = prose.index(of: font as! CTFont)
            var glyphs = [CGGlyph](repeating: 0, count: count), positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            CTRunGetPositions(run, CFRange(), &positions)
            for i in glyphs.indices {
                guard let slot = prose.slot(font: index, glyph: glyphs[i]) else { continue }
                draw(slot, x: Float(x) + Float(positions[i].x) + slot.dx, y: Float(baseline) - Float(positions[i].y) + slot.dy, color: color)
            }
        }
    }

    private func rule(_ y: Int) {
        inst.append(Instance(x: Float(margin), y: Float(y), w: Float(viewW - 2 * margin), h: 1, u: -1, v: 0, color: hair))
    }

    private var inset: Int { Int(12 * scale) }
    private var columns: Int { max(1, (viewW - 2 * margin) / Int(80 * scale)) }
    private var cellH: Int { Int(82 * scale) }

    /// Use glyph IDs, including alternates and ligatures with no Unicode code point.
    /// Only the visible rows get bitmaps, even in a collection with tens of thousands of glyphs.
    private func drawGrid(_ descriptor: CTFontDescriptor) {
        let font = CTFontCreateWithFontDescriptor(descriptor, 30 * scale, nil)
        let index = prose.index(of: font)
        let labels = NSFont.monospacedDigitSystemFont(ofSize: 10 * scale, weight: .regular)
        let width = viewW - 2 * margin, cols = columns
        let first = max(0, (scrollY - inset) / cellH) * cols
        let end = min(count, ((scrollY + viewH) / cellH + 1) * cols)
        guard first < end else { return }
        for i in first..<end {
            let x = margin + (2 * (i % cols) + 1) * width / (2 * cols)
            let y = inset + i / cols * cellH - scrollY
            if i % cols == 0 && i > 0 { rule(y) }
            if let slot = prose.slot(font: index, glyph: CGGlyph(i)) {
                draw(slot, x: Float(x) - slot.w / 2, y: Float(y + cellH / 3) - slot.h / 2, color: theme.fg)
            }
            let text = codes?[CGGlyph(i)].map { String(format: "U+%04X", $0) } ?? "GID \(i)"
            let label = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: labels]))
            draw(label, x: x - Int(CTLineGetTypographicBounds(label, nil, nil, nil) / 2), baseline: y + cellH - Int(13 * scale), color: dim)
        }
    }

    override func build() {
        inst.removeAll(keepingCapacity: true)
        batches.removeAll(keepingCapacity: true)
        if let descriptor {
            if grid { drawGrid(descriptor) }
            else {
                rule(ruleY - scrollY)
                for row in rows {
                    let y = row.baseline - scrollY
                    if y + row.height < 0 { continue }
                    if y - row.height > viewH { break }
                    draw(row.line, x: row.x, baseline: y, color: row.color)
                }
            }
        } else {
            let text = loading ? String(localized: .fontLoading) : String(localized: .fontFailed)
            let label = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 14 * scale)]))
            draw(label, x: (viewW - Int(CTLineGetTypographicBounds(label, nil, nil, nil))) / 2, baseline: viewH / 2, color: dim)
        }
        batches.append(GPU.Batch(count: inst.count, atlas: prose.texture, pictures: prose.pictures))
        drawScrollBar()
    }
}
