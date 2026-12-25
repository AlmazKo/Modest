import AppKit

/// 0xRRGGBB -> the packed form the shader reads (R in the low byte).
func rgb(_ hex: UInt32, _ alpha: UInt32 = 255) -> UInt32 {
    (hex >> 16 & 0xFF) | (hex & 0xFF00) | (hex & 0xFF) << 16 | alpha << 24
}

extension NSColor {
    /// The ink of a query that found nothing — in the find strip and in the tree's search. The system's red is a signal
    /// light, too bright for a word on a pale ground: darker there, as it stands in the dark.
    static let notFound = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .systemRed : NSColor(srgbRed: 0.78, green: 0.13, blue: 0.16, alpha: 1)
    }
}

struct Theme {
    var bg, fg, lineNumber, currentLine, selection, cursor: UInt32
    var searchMatch, modified, added: UInt32
    var matchedBrace, guide: UInt32   // the bracket pair at the caret and the line down its block
    var matchedTag: UInt32            // the names of a tag at the caret and of its partner; the brace's colour where IDEA's is not known
    var error: UInt32                 // the wave under a syntax error and its mark on the right edge
    var link: UInt32                  // a name under the pointer that ⌘-click would follow
    var gridLine, foldedText: UInt32
    var kinds: [UInt32]   // indexed by Kind

    init(bg: UInt32, fg: UInt32, lineNumber: UInt32, currentLine: UInt32, selection: UInt32, cursor: UInt32,
         key: UInt32, string: UInt32, number: UInt32, keyword: UInt32, comment: UInt32, meta: UInt32, yamlKey: UInt32,
         search: UInt32, modified: UInt32, added: UInt32, function: UInt32, type: UInt32, constant: UInt32, brace: UInt32, tag: UInt32? = nil, error: UInt32, link: UInt32,
         gridLine: UInt32, foldedText: UInt32) {
        self.gridLine = rgb(gridLine); self.foldedText = rgb(foldedText)
        self.error = rgb(error); self.link = rgb(link)
        matchedBrace = rgb(brace); guide = rgb(lineNumber, 150); matchedTag = rgb(tag ?? brace)
        searchMatch = rgb(search); self.modified = rgb(modified); self.added = rgb(added)
        self.bg = rgb(bg); self.fg = rgb(fg); self.lineNumber = rgb(lineNumber)
        self.currentLine = rgb(currentLine); self.selection = rgb(selection); self.cursor = rgb(cursor)
        kinds = [fg, key, string, number, keyword, comment, fg, meta, yamlKey,
                 // heading, strong, emphasis, strongEmphasis, code, strike, link, marker, quote, codeBlock
                 keyword, fg, fg, fg, fg, comment, number, comment, comment, fg,
                 function, type, constant,
                 key, function].map { rgb($0) }   // codeInfo, builtinType
    }

    var background: NSColor {
        NSColor(srgbRed: CGFloat(bg & 0xFF) / 255, green: CGFloat(bg >> 8 & 0xFF) / 255, blue: CGFloat(bg >> 16 & 0xFF) / 255, alpha: 1)
    }

    static let families = ["IDEA", "IDEA Classic / Darcula", "GitHub"]

    static func named(_ family: String, dark: Bool) -> Theme {
        switch (family, dark) {
        case ("IDEA Classic / Darcula", false): return classicLight
        case ("IDEA Classic / Darcula", true): return darcula
        case ("GitHub", false): return githubLight
        case ("GitHub", true): return githubDark
        case (_, true): return ideaDark
        default: return ideaLight
        }
    }

    static let ideaLight = Theme(bg: 0xFFFFFF, fg: 0x080808, lineNumber: 0xAEB3C2, currentLine: 0xF5F8FE, selection: 0xA6D2FF, cursor: 0x000000,
                                 key: 0x871094, string: 0x067D17, number: 0x1750EB, keyword: 0x0033B3, comment: 0x8C8C8C, meta: 0x9E880D, yamlKey: 0x0033B3,
                                 search: 0xFCD47E, modified: 0x6DA1E3, added: 0x55A76A, function: 0x00627A, type: 0x080808, constant: 0x871094, brace: 0x93D9D9, tag: 0xEDEBFC, error: 0xE5453D, link: 0x2470B3,
                                 gridLine: 0xEBECF0, foldedText: 0x414D41)
    static let ideaDark = Theme(bg: 0x1E1F22, fg: 0xBCBEC4, lineNumber: 0x4B5059, currentLine: 0x26282E, selection: 0x214283, cursor: 0xCED0D6,
                                key: 0xC77DBB, string: 0x6AAB73, number: 0x2AACB8, keyword: 0xCF8E6D, comment: 0x7A7E85, meta: 0xB3AE60, yamlKey: 0xCF8E6D,
                                search: 0x2D543F, modified: 0x375FAD, added: 0x549159, function: 0x56A8F5, type: 0xBCBEC4, constant: 0xC77DBB, brace: 0x43454A, tag: 0x454846, error: 0xFA6675, link: 0x548AF7,
                                gridLine: 0x313438, foldedText: 0x868991)
    static let classicLight = Theme(bg: 0xFFFFFF, fg: 0x000000, lineNumber: 0x999999, currentLine: 0xFFFAE3, selection: 0xA9D2FF, cursor: 0x000000,
                                    key: 0x660E7A, string: 0x008000, number: 0x0000FF, keyword: 0x000080, comment: 0x808080, meta: 0x808000, yamlKey: 0x000080,
                                    search: 0xFFDD77, modified: 0x6897BB, added: 0x629755, function: 0x000000, type: 0x000080, constant: 0x660E7A, brace: 0x99CCFF, error: 0xCC0000, link: 0x0000FF,
                                    gridLine: 0xE6E6E6, foldedText: 0x666666)
    static let darcula = Theme(bg: 0x2B2B2B, fg: 0xA9B7C6, lineNumber: 0x808080, currentLine: 0x323232, selection: 0x214283, cursor: 0xBBBBBB,
                               key: 0x9876AA, string: 0x6A8759, number: 0x6897BB, keyword: 0xCC7832, comment: 0x808080, meta: 0xBBB529, yamlKey: 0xCC7832,
                               search: 0x32593D, modified: 0x467CDA, added: 0x629755, function: 0xFFC66D, type: 0xA9B7C6, constant: 0x9876AA, brace: 0x3B514D, error: 0xFF6B68, link: 0x589DF6,
                               gridLine: 0x373737, foldedText: 0x8C8C8C)
    static let githubLight = Theme(bg: 0xFFFFFF, fg: 0x1F2328, lineNumber: 0x8C959F, currentLine: 0xF6F8FA, selection: 0xBBDFFF, cursor: 0x1F2328,
                                   key: 0x0550AE, string: 0x0A3069, number: 0x0550AE, keyword: 0x0550AE, comment: 0x6E7781, meta: 0x953800, yamlKey: 0x116329,
                                   search: 0xFFEFAE, modified: 0x9A6700, added: 0x1A7F37, function: 0x8250DF, type: 0x953800, constant: 0x0550AE, brace: 0xB6E3C3, error: 0xCF222E, link: 0x0969DA,
                                   gridLine: 0xD1D9E0, foldedText: 0x59636E)
    static let githubDark = Theme(bg: 0x0D1117, fg: 0xE6EDF3, lineNumber: 0x6E7681, currentLine: 0x161B22, selection: 0x264F78, cursor: 0xE6EDF3,
                                  key: 0x79C0FF, string: 0xA5D6FF, number: 0x79C0FF, keyword: 0x79C0FF, comment: 0x8B949E, meta: 0xFFA657, yamlKey: 0x7EE787,
                                  search: 0x5A4410, modified: 0xD29922, added: 0x3FB950, function: 0xD2A8FF, type: 0xFFA657, constant: 0x79C0FF, brace: 0x2B5A3C, error: 0xF85149, link: 0x4493F8,
                                  gridLine: 0x3D444D, foldedText: 0x9198A1)
}

enum Settings {
    static let changed = Notification.Name("ModestSettingsChanged")
    private static var d: UserDefaults { .standard }

    enum Appearance: String, CaseIterable {
        case system, light, dark

        @MainActor func apply() {
            switch self {
            case .system: NSApp.appearance = nil
            case .light: NSApp.appearance = NSAppearance(named: .aqua)
            case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
            }
        }
    }

    static var savedAppearance: Appearance { Appearance(rawValue: d.string(forKey: "appearance") ?? "") ?? .system }

    @MainActor static var appearance: Appearance {
        get { savedAppearance }
        set {
            d.set(newValue.rawValue, forKey: "appearance")
            newValue.apply()
            notify()
        }
    }

    static var themeFamily: String {
        get { d.string(forKey: "theme") ?? "IDEA" }
        set { d.set(newValue, forKey: "theme"); notify() }
    }
    /// Empty: the system's fixed-pitch font. Any other is the user's own choice.
    static var fontFamily: String {
        get { d.string(forKey: "fontFamily") ?? "" }
        set {
            // The weights are another family's faces: they go back to that family's own.
            if newValue != fontFamily { d.removeObject(forKey: "fontFace"); d.removeObject(forKey: "fontBoldFace") }
            d.set(newValue, forKey: "fontFamily")
            notify()
        }
    }
    /// The face the text is set in and the one bold text is set in, as in IDEA's Main weight and Bold weight:
    /// PostScript names of faces of the family. Empty: its Regular, and its Bold.
    static var fontFace: String {
        get { d.string(forKey: "fontFace") ?? "" }
        set {
            // A bold no heavier than the text would not read as bold: it goes back to automatic.
            if newValue != fontFace { d.removeObject(forKey: "fontBoldFace") }
            d.set(newValue, forKey: "fontFace")
            notify()
        }
    }
    static var fontBoldFace: String {
        get { d.string(forKey: "fontBoldFace") ?? "" }
        set { d.set(newValue, forKey: "fontBoldFace"); notify() }
    }
    /// Draws the font's ligatures: -> != >= as one shape. On unless switched off; the text itself is untouched.
    /// In a tab: the file's icon before its name, and the name with its extension. Both on unless switched off.
    static var tabIcons: Bool {
        get { d.object(forKey: "tabIcons") == nil || d.bool(forKey: "tabIcons") }
        set { d.set(newValue, forKey: "tabIcons"); notify() }
    }
    static var tabExtensions: Bool {
        get { d.object(forKey: "tabExtensions") == nil || d.bool(forKey: "tabExtensions") }
        set { d.set(newValue, forKey: "tabExtensions"); notify() }
    }
    static var ligatures: Bool {
        get { d.bool(forKey: "ligatures") }
        set { d.set(newValue, forKey: "ligatures"); notify() }
    }

    private static func points(_ size: Double, in range: ClosedRange<Int>) -> Double {
        let clamped = min(max(size, Double(range.lowerBound)), Double(range.upperBound))
        return (clamped * 10).rounded() / 10
    }

    static let fontSizes = 8...48
    static var fontSize: CGFloat {
        get { let s = d.double(forKey: "fontSize"); return s > 0 ? points(s, in: fontSizes) : 12 }
        set { d.set(points(newValue, in: fontSizes), forKey: "fontSize"); notify() }
    }

    /// The size of the text of a Markdown page: its base, which the headings and the code on the page are set from.
    /// Its own setting — prose in a proportional face wants to be larger than code in a fixed one.
    static let pageSizes = 11...24
    static var pageSize: CGFloat {
        get { let s = d.double(forKey: "pageSize"); return s > 0 ? points(s, in: pageSizes) : 15 }
        set { d.set(points(newValue, in: pageSizes), forKey: "pageSize"); notify() }
    }

    /// Line height as a multiple of the font's own; 1.2 is IDEA's default, ours is 1.1.
    static let lineSpacings = 1...3
    static var lineSpacing: Double {
        get { let s = d.double(forKey: "lineSpacing"); return s >= 1 && s <= 3 ? s : 1.1 }
        set { d.set(newValue, forKey: "lineSpacing"); notify() }
    }

    static var sideBySide: Bool {
        get { d.bool(forKey: "sideBySide") }
        set { d.set(newValue, forKey: "sideBySide") }
    }
    static var softWrap: Bool {
        get { d.bool(forKey: "softWrap") }
        set { d.set(newValue, forKey: "softWrap"); notify() }
    }
    /// Markdown shown without its markup, except on the line the caret is in. On unless switched off.
    static var renderMarkdown: Bool {
        get { d.object(forKey: "renderMarkdown") == nil || d.bool(forKey: "renderMarkdown") }
        set { d.set(newValue, forKey: "renderMarkdown"); notify() }
    }
    /// A picture's clear parts on a chessboard (on unless switched off), and a grid of its pixels when it is zoomed far in.
    static var pictureChessboard: Bool {
        get { d.object(forKey: "pictureChessboard") == nil || d.bool(forKey: "pictureChessboard") }
        set { d.set(newValue, forKey: "pictureChessboard") }
    }
    static var pictureGrid: Bool {
        get { d.bool(forKey: "pictureGrid") }
        set { d.set(newValue, forKey: "pictureGrid") }
    }
    static var minimap: Bool {
        get { d.bool(forKey: "minimap") }
        set { d.set(newValue, forKey: "minimap"); notify() }
    }
    /// The strip along the bottom with the caret's position and the file's encoding. Off unless switched on.
    static var statusBar: Bool {
        get { d.bool(forKey: "statusBar") }
        set { d.set(newValue, forKey: "statusBar"); notify() }
    }
    static let treeSizes = 8...18
    static var treeSize: CGFloat {
        get { let s = d.double(forKey: "treeSize"); return s > 0 ? points(s, in: treeSizes) : 13 }
        set { d.set(points(newValue, in: treeSizes), forKey: "treeSize"); notify() }
    }
    static let treeSpacings = 2...10
    static var treeSpacing: Int {
        get { let gap = d.integer(forKey: "treeSpacing"); return treeSpacings.contains(gap) ? gap : 6 }
        set { d.set(newValue, forKey: "treeSpacing"); notify() }
    }
    static var treeGuides: Bool {
        get { d.object(forKey: "treeGuides") == nil || d.bool(forKey: "treeGuides") }
        set { d.set(newValue, forKey: "treeGuides"); notify() }
    }

    /// The git marks at the right of the tree's rows: a letter by a changed file, a dot by a folder with changes
    /// inside. Off unless switched on: the names' colours say the same, and the names get the room.
    static var treeGitMarks: Bool {
        get { d.bool(forKey: "treeGitMarks") }
        set { d.set(newValue, forKey: "treeGitMarks"); notify() }
    }
    /// Folders that hold nothing but one folder share a row with it ("src/main/java"), as IDEA compacts
    /// middle packages. On unless switched off.
    static var treeCompactFolders: Bool {
        get { d.object(forKey: "treeCompactFolders") == nil || d.bool(forKey: "treeCompactFolders") }
        set { d.set(newValue, forKey: "treeCompactFolders"); notify() }
    }
    /// The terminal scripts run in, by bundle identifier; empty — the one `.command` files open in.
    static var runTerminal: String {
        get { d.string(forKey: "runTerminal") ?? "" }
        set { d.set(newValue, forKey: "runTerminal"); notify() }
    }
    static var treeHiddenFiles: Bool {
        get { d.object(forKey: "treeHiddenFiles") == nil || d.bool(forKey: "treeHiddenFiles") }
        set { d.set(newValue, forKey: "treeHiddenFiles"); notify() }
    }
    /// Whether the tree lists what git ignores (build output, caches) — pale when it does. Shown unless switched off.
    static var treeIgnoredFiles: Bool {
        get { d.object(forKey: "treeIgnoredFiles") == nil || d.bool(forKey: "treeIgnoredFiles") }
        set { d.set(newValue, forKey: "treeIgnoredFiles"); notify() }
    }
    /// What the folder tree shows beside a file's name: "size", "date" (last modified) or "none".
    static var treeDetail: String {
        get { d.string(forKey: "treeDetail") ?? "size" }
        set { d.set(newValue, forKey: "treeDetail"); notify() }
    }
    static var syntaxErrors: Bool {
        get { d.object(forKey: "syntaxErrors") == nil || d.bool(forKey: "syntaxErrors") }
        set { d.set(newValue, forKey: "syntaxErrors"); notify() }
    }
    /// Changed files are written without being asked to, as IDEA does it: when the app is left, after a pause
    /// in the typing, before a file is closed. On unless switched off.
    static var autosave: Bool {
        get { d.object(forKey: "autosave") == nil || d.bool(forKey: "autosave") }
        set { d.set(newValue, forKey: "autosave"); notify() }
    }
    /// What a file opens folded, as IDEA's "Fold by default": the imports (on), comments of several lines (off).
    static var foldImports: Bool {
        get { d.object(forKey: "foldImports") == nil || d.bool(forKey: "foldImports") }
        set { d.set(newValue, forKey: "foldImports"); notify() }
    }
    static var foldComments: Bool {
        get { d.bool(forKey: "foldComments") }
        set { d.set(newValue, forKey: "foldComments"); notify() }
    }
    /// The caret's shape: a bar before the character, a line under it, or a block over it.
    enum Caret: String, CaseIterable {
        case bar, underline, block
    }
    static var caret: Caret {
        get { d.string(forKey: "caret").flatMap(Caret.init) ?? .bar }
        set { d.set(newValue.rawValue, forKey: "caret"); notify() }
    }

    enum Whitespace: String, CaseIterable {
        case all, selection, trailing
    }

    static var showInvisibles: Bool {
        get { d.bool(forKey: "showInvisibles") }
        set { d.set(newValue, forKey: "showInvisibles"); notify() }
    }
    static var whitespace: Whitespace {
        get { Whitespace(rawValue: d.string(forKey: "whitespace") ?? "") ?? .all }
        set { d.set(newValue.rawValue, forKey: "whitespace"); notify() }
    }
    static var showLineEndings: Bool {
        get { d.object(forKey: "showLineEndings") == nil || d.bool(forKey: "showLineEndings") }
        set { d.set(newValue, forKey: "showLineEndings"); notify() }
    }

    static var lineNumbers: Bool {
        get { d.object(forKey: "lineNumbers") == nil || d.bool(forKey: "lineNumbers") }
        set { d.set(newValue, forKey: "lineNumbers"); notify() }
    }

    /// CoreText only, so the launch path can call it off the main thread.
    static func font(family: String, size: CGFloat) -> CTFont {
        let desc = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: family] as CFDictionary)
        let font = CTFontCreateWithFontDescriptor(desc, size, nil)
        if !family.isEmpty, CTFontCopyFamilyName(font) as String == family { return font }
        return CTFontCreateUIFontForLanguage(.userFixedPitch, size, nil) ?? font   // none chosen, or the chosen one is gone
    }

    static func weight(_ font: CTFont) -> CGFloat {
        ((CTFontCopyTraits(font) as NSDictionary)[kCTFontWeightTrait] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0
    }

    /// A face by its PostScript name, when it is installed and belongs to the family the regular font is of.
    private static func face(_ name: String, like regular: CTFont, size: CGFloat) -> CTFont? {
        guard !name.isEmpty else { return nil }
        let font = CTFontCreateWithName(name as CFString, size, nil)
        // Not by its name coming back the same: a variable font's Bold answers as "Regular_Bold". An unknown
        // name comes back as some other family's font.
        return CTFontCopyFamilyName(font) == CTFontCopyFamilyName(regular) ? font : nil
    }

    /// The four faces text is drawn in — regular, bold, italic, bold italic — for the family and the weights
    /// chosen. A family without a bold or italic face falls back to the regular one. CoreText only.
    static func fonts(family: String, face main: String, bold: String, size: CGFloat) -> [CTFont] {
        let base = font(family: family, size: size)
        let regular = face(main, like: base, size: size) ?? base
        func with(_ traits: CTFontSymbolicTraits, _ font: CTFont) -> CTFont {
            CTFontCreateCopyWithSymbolicTraits(font, 0, nil, traits, traits) ?? font
        }
        var heavy = face(bold, like: base, size: size) ?? with(.traitBold, regular)
        if weight(heavy) <= weight(regular) {
            // The text is as heavy as the family's Bold already: bold is the heaviest face there is.
            let all = CTFontDescriptorCreateMatchingFontDescriptors(CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: CTFontCopyFamilyName(regular)] as CFDictionary), nil) as? [CTFontDescriptor] ?? []
            let upright = all.map { CTFontCreateWithFontDescriptor($0, size, nil) }.filter { !CTFontGetSymbolicTraits($0).contains(.traitItalic) }
            if let heaviest = upright.max(by: { weight($0) < weight($1) }), weight(heaviest) > weight(regular) { heavy = heaviest }
        }
        return [regular, heavy, with(.traitItalic, regular), with(.traitItalic, heavy)]
    }

    private static func notify() { NotificationCenter.default.post(name: changed, object: nil) }
}
