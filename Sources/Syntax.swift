import Foundation

enum Language: Equatable {
    case plain, markdown
    case code(CodeLanguage)   // highlighted by tree-sitter
    case light(CodeLanguage)
    case lexical(LexicalLanguage)

    /// By extension, else by the file's name (Dockerfile, Makefile, .zshrc), else by its "#!" line, else
    /// by what its first hundred characters look like (JSON or XML under an extension of somebody's own).
    init(url: URL?, lines: TextLines = [[]], bytes: Int? = nil) {
        let size = bytes ?? lines.byteCount ?? 0
        let ext = url?.pathExtension.lowercased() ?? ""
        let largeFile = size >= DocumentFile.plainSize
        if ext == "csv" || ext == "tsv" || ext == "tab" { self = .plain; return }
        if ext == "md" || ext == "markdown" || ext == "mdx" {
            self = largeFile ? .plain : .markdown
            return
        }
        if let dialect = LexicalLanguage(name: ext.isEmpty ? url?.lastPathComponent ?? "" : ext) {
            self = largeFile ? .plain : .lexical(dialect)
            return
        }
        let known = CodeLanguage(fileExtension: ext, url: url)
        let code = known ?? (largeFile ? nil : CodeLanguage(fileName: url?.lastPathComponent ?? "")
            ?? CodeLanguage(shebang: lines.first ?? [])) ?? CodeLanguage(sniffing: lines)
        if ext == "jsonl" || ext == "ndjson" || (known == .json && size >= DocumentFile.jsonSize) {
            self = .light(.json)
        } else if let code, code == .xml || code == .html || code == .yaml {
            let large = size >= MarkupLight.threshold || (bytes == nil && Highlighter.largeStructuredText(lines))
            self = large ? .light(code) : .code(code)
        } else if largeFile {
            self = known == .json ? .code(.json) : .plain
        } else {
            self = code.map(Language.code) ?? .plain
        }
    }

    /// What toggleComment puts in front of a line; nil where the language has no line comment.
    var lineComment: String? {
        switch self {
        case .plain: return "#"
        case .markdown: return nil
        case .lexical(let dialect): return dialect.base.lineComment
        case .code(let c), .light(let c): return c.lineComment
        }
    }

    /// A file of blocks at all: prose has lines that go on indented, and none of them is a block to draw a guide down.
    var hasBlocks: Bool {
        switch self {
        case .plain, .markdown: return false
        default: return true
        }
    }

    /// The word a block ends with on a line of its own, where it is a word and not a bracket: Ruby, Lua.
    var blockEndWord: String? { self == .code(.ruby) || self == .code(.lua) ? "end" : nil }

    /// Tags make the blocks: XML, HTML, read in full or lightly.
    var isMarkup: Bool { [.code(.xml), .code(.html), .light(.xml), .light(.html)].contains(self) }

    var usesBraces: Bool {
        if self == .light(.json) { return true }
        if case .lexical(let dialect) = self { return dialect == .usda || dialect.base.usesBraces }
        if case .code(let c) = self { return c.usesBraces }
        return false
    }

    var indent: Int {
        if case .code(let c) = self { return c.indent }
        if case .lexical(let dialect) = self { return dialect.base.indent }
        return 2
    }
}

enum Kind: UInt8 {
    case plain, key, string, number, keyword, comment, punct, meta, yamlKey
    // Markdown, which is styled as well as coloured.
    case heading, strong, emphasis, strongEmphasis, code, strike, link, marker, quote, codeBlock
    // Code.
    case function, type, constant
    // Markdown again: the language named after a code fence.
    case codeInfo
    case builtinType

    static let bold: UInt8 = 1, italic: UInt8 = 2, underline: UInt8 = 4, strikethrough: UInt8 = 8, tinted: UInt8 = 16

    /// How each kind is drawn besides its colour, indexed by raw value.
    static let styles: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0, 0,
                                  bold, bold, italic, bold | italic, tinted, strikethrough, underline, 0, italic, 0,
                                  0, 0, 0,
                                  italic, 0]
}

private typealias Line = UnsafeBufferPointer<UInt16>
private typealias Kinds = UnsafeMutablePointer<UInt8>?

/// Colours a line. Code goes through a tree-sitter SyntaxTree; Markdown has its own line-at-a-time
/// tokenizer, where `states[i]` is the carry-over state at the start of line i (1 inside a code fence),
/// computed lazily top-down.
@MainActor final class Highlighter {
    private static let embeddedLineLimit = 5000
    private static let errorScanLineLimit = 1_000_000
    private(set) var language = Language.plain
    /// A background parse finished: what is on screen can now be coloured.
    var onChange: (() -> Void)?
    private var states: [Int32] = [0]
    private var tree: SyntaxTree?
    private enum LightIndex: Sendable {
        case markup(MarkupLight)
        case data(StructuredLight)
        case lexical(LineLexer)

        func updated(_ lines: TextLines, from: Int, through: Int) -> Self? {
            switch self {
            case .markup(let index): return index.updated(lines, from: from, through: through).map(Self.markup)
            case .data(let index): return index.updated(lines, from: from, through: through).map(Self.data)
            case .lexical(let index): return index.updated(lines, from: from, through: through).map(Self.lexical)
            }
        }
    }

    private var light: LightIndex?
    var hasLightIndex: Bool { light != nil }
    var lightPending: Bool { indexing != nil }
    private var structured: StructuredLight? {
        if case .data(let index) = light { return index }
        return nil
    }
    private var indexing: Task<LightIndex?, Never>?
    private var validThrough = -1, dirtyThrough = -1
    private var lightUnits = 0

    nonisolated static func largeStructuredText(_ lines: TextLines) -> Bool { units(lines) >= MarkupLight.threshold }

    private func indexLight(_ lines: TextLines, from: Int = 0, through: Int = Int.max) {
        guard let light else { return }
        if case .lexical(let index) = light, !index.language.needsIndex { return }
        let last = max(dirtyThrough, through)
        dirtyThrough = last
        indexing?.cancel()
        validThrough = min(validThrough, from)
        let first = max(0, validThrough)
        request += 1
        let r = request
        let work = Task.detached(priority: .userInitiated) {
            light.updated(lines, from: first, through: last)
        }
        indexing = work
        Task { [weak self] in
            guard let result = await work.value, let self, request == r else { return }
            self.light = result
            indexing = nil
            dirtyThrough = -1
            validThrough = lines.count
            Trace.mark("light indexed \(lines.count) lines")
            onChange?()
        }
    }

    func lightFold(_ line: Int) -> Int? {
        guard line < validThrough else { return nil }
        let end: Int?
        switch light {
        case .markup(let index): end = index.folds[line]
        case .data(let index): end = index.fold(line)
        case .lexical, nil: return nil
        }
        guard let end, end < validThrough else { return nil }
        return end
    }
    private var request = 0
    /// Markdown: a fenced block owns its tree or lexical highlighter. Rebuild it on the first edit
    /// that reaches the block. `first` is the first line of code after the fence.
    private struct Block {
        let first: Int, lines: TextLines
        let language: CodeLanguage?, tree: SyntaxTree?
        let lexical: Highlighter?
        var end: Int { first + lines.count }
    }
    private var blocks = [Block]()
    private var compiling = Set<CodeLanguage>()
    /// HTML: what is inside a <script> or a <style> has a syntax tree of its own, over a copy of just that
    /// text. They are found again whenever the file's tree changes; a tree whose text has not changed is kept.
    private struct Embed {
        let start: Pos, end: Pos
        let language: CodeLanguage
        let lines: TextLines
        let tree: SyntaxTree?
    }
    private var embeds = [Embed]()
    private var embedsStamp = -2

    // A dense JSON tree can cost over 30 bytes per UTF-16 unit. Count once, then track edits
    // (including undo) without walking the file on each keystroke.
    nonisolated private static let jsonLimit = UserDefaults.standard.bool(forKey: "fullJSONParsing") ? Int.max : 5 * 512 * 1024
    private var jsonUnits = 0
    nonisolated private static func units(_ lines: TextLines) -> Int {
        lines.indexed ? lines.unitCount : lines.reduce(-1) { $0 + $1.count + 1 }
    }
    var traceMode: String {
        switch language {
        case .plain: return "plain"
        case .markdown: return "markdown"
        case .light(let code): return code.rawValue + "-light"
        case .lexical(let dialect): return dialect.rawValue + "-light"
        case .code(.json) where jsonUnits > Self.jsonLimit: return "json-lines"
        case .code(let code): return code.rawValue + (tree == nil ? "-pending" : "-tree")
        }
    }

    nonisolated static func largeJSON(_ lines: TextLines) -> Bool { units(lines) > jsonLimit }

    func setLanguage(_ language: Language, lines: TextLines, partial: Bool = false, prepared: SyntaxTree.Preparation? = nil) {
        self.language = language
        suspend()
        if case .lexical(let dialect) = language {
            light = .lexical(LineLexer(dialect))
            indexLight(lines)
            return
        }
        if case .light(let code) = language {
            light = code == .json || code == .yaml ? .data(StructuredLight(yaml: code == .yaml))
                                                    : .markup(MarkupLight(html: code == .html))
            indexLight(lines)
            return
        }
        if language == .code(.xml) || language == .code(.html) || language == .code(.yaml) { lightUnits = Self.units(lines) }
        if language == .code(.json) {
            jsonUnits = Self.units(lines)
            if partial { return }
            if jsonUnits > Self.jsonLimit { setLanguage(.light(.json), lines: lines); return }
        }
        if case .code(let code) = language { plant(code, lines, prepared: prepared) }
    }

    /// A background tab keeps the language for editing commands, but no parse or line state.
    func suspend() {
        request += 1
        indexing?.cancel()
        indexing = nil
        light = nil
        validThrough = -1; dirtyThrough = -1
        states = [0]
        blocks.removeAll()
        embeds.removeAll(); embedsStamp = -2
        tree = nil
    }

    /// Makes the syntax tree. The first file of a language compiles that language's query, which is slow
    /// enough to be done off the main thread; the text shows uncoloured until it is back.
    private func plant(_ code: CodeLanguage, _ lines: TextLines, prepared: SyntaxTree.Preparation? = nil) {
        func adopt(_ t: SyntaxTree?) {
            tree = t
            t?.onParsed = { [weak self] in self?.onChange?() }
        }
        if let tree = prepared?.completedTree { adopt(tree); return }
        if prepared == nil, QuerySet.isReady(code) { adopt(SyntaxTree(language: code, lines: lines)); return }
        let r = request
        let preparation = prepared ?? SyntaxTree.Preparation(code, lines)
        preparation.whenReady { [weak self] t in
            guard let self, self.request == r else { return }   // the text or the language moved on
            adopt(t)
            self.onChange?()
        }
    }

    private func embedded(_ lines: TextLines) -> [Embed] {
        guard language == .code(.html) || language == .code(.http), let tree else { return [] }
        let stamp = tree.stamp
        if stamp == embedsStamp { return embeds }
        embedsStamp = stamp
        let old = embeds
        embeds = tree.embedded(lines).compactMap { e in
            guard e.end.line < lines.count, e.end.line - e.start.line < Self.embeddedLineLimit else { return nil }
            let code = TextLines((e.start.line...e.end.line).map { i -> [UInt16] in
                let l = lines[i]
                let from = i == e.start.line ? min(e.start.col, l.count) : 0, to = i == e.end.line ? min(e.end.col, l.count) : l.count
                return from < to ? Array(l[from..<to]) : []
            })
            if let kept = old.first(where: { $0.language == e.language && $0.tree != nil && $0.lines == code }) {
                return Embed(start: e.start, end: e.end, language: e.language, lines: kept.lines, tree: kept.tree)
            }
            var made: SyntaxTree?
            if QuerySet.isReady(e.language) {
                made = SyntaxTree(language: e.language, lines: code)
                made?.onParsed = { [weak self] in self?.onChange?() }
            } else if compiling.insert(e.language).inserted {
                // The first block of a language compiles its query off the main thread, like a first file does.
                let language = e.language
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    _ = QuerySet.get(language)
                    DispatchQueue.main.async {
                        self?.embedsStamp = -2
                        self?.onChange?()
                    }
                }
            }
            return Embed(start: e.start, end: e.end, language: e.language, lines: code, tree: made)
        }
        return embeds
    }

    /// The buffer is about to change at `start`; `lines` is still the old text.
    func willEdit(at start: Pos, lines: TextLines) { tree?.willEdit(at: start, lines: lines) }

    /// The buffer replaced start..<oldEnd (`removed` UTF-16 units) with text now ending at newEnd.
    func edited(start: Pos, oldEnd: Pos, removed: Int, newEnd: Pos, lines: TextLines) {
        // Markdown: emphasis runs over the lines of a paragraph, so a mark typed here can change the lines above.
        var from = start.line
        if language == .markdown { while from > 0, start.line - from < markdownReach, !lines[from - 1].isEmpty { from -= 1 } }
        if states.count > from + 1 { states.removeSubrange((from + 1)...) }
        blocks.removeAll { $0.end >= start.line }
        if light != nil {
            indexLight(lines, from: start.line, through: oldEnd.line == newEnd.line ? newEnd.line : Int.max)
            return
        }
        guard case .code = language else { return }
        var inserted = newEnd.col - start.col
        if newEnd.line > start.line {
            inserted = lines[start.line].count - start.col + 1 + newEnd.col
            for i in (start.line + 1)..<newEnd.line { inserted += lines[i].count + 1 }
        }
        if case .code(let code) = language, code == .xml || code == .html || code == .yaml {
            lightUnits += inserted - removed
            if lightUnits >= MarkupLight.threshold {
                setLanguage(.light(code), lines: lines)
                return
            }
        }
        if language == .code(.json) {
            jsonUnits += inserted - removed
            if jsonUnits > Self.jsonLimit {
                setLanguage(.light(.json), lines: lines)
                return
            }
        }
        if let tree {
            tree.edit(start: start, oldEnd: oldEnd, removed: removed, inserted: inserted, newEnd: newEnd, lines: lines)
        } else if case .code(let code) = language {
            request += 1   // a tree being made for the old text is no use: start over with this one
            plant(code, lines)
        }
    }

    /// Only tree-free modes accept a clipped line.
    func displayLine(_ line: Int, _ lines: TextLines, columns: Int) -> [UInt16] {
        if tree == nil, language == .plain || language == .code(.json) || light != nil {
            return lines.display(line, columns: columns)
        }
        return lines[line]
    }

    /// Fills kinds[0..<lines[line].count]. True when the whole line belongs to a Markdown code block
    /// (fence lines included) and so gets a background across the full width.
    @discardableResult
    func tokenize(_ line: Int, _ lines: TextLines, _ kinds: inout [UInt8], shown: [UInt16]? = nil) -> Bool {
        let n = shown?.count ?? lines.length(line)
        if kinds.count < max(n, 1) { kinds = [UInt8](repeating: 0, count: max(n * 2, 256)) }
        if let tree {
            if let k = tree.kinds(line, lines), k.count == n {
                kinds.replaceSubrange(0..<n, with: k)
            } else {
                kinds.withUnsafeMutableBufferPointer { $0.baseAddress!.update(repeating: 0, count: n) }
            }
            // Embedded HTML scripts, styles and HTTP request bodies have their own trees.
            for e in embedded(lines) where line >= e.start.line && line <= e.end.line {
                let at = line == e.start.line ? e.start.col : 0
                guard let k = e.tree?.kinds(line - e.start.line, e.lines), at + k.count <= n else { continue }
                kinds.replaceSubrange(at..<(at + k.count), with: k)
            }
            return false
        }
        var block = false, backed = false
        kinds.withUnsafeMutableBufferPointer { kp in
            kp.baseAddress!.update(repeating: 0, count: n)
            if case .lexical(let index) = light {
                index.color(line, shown ?? lines[line], validThrough: validThrough, into: kp.baseAddress!)
                return
            }
            if case .markup(let markup) = light {
                markup.color(line, shown ?? lines[line], lines, validThrough: validThrough, into: kp.baseAddress!)
                return
            }
            if language == .light(.yaml), let structured {
                let index = line <= validThrough ? structured : StructuredLight(yaml: true)
                index.colorYAML(line, text: shown ?? lines[line], colors: kp.baseAddress!)
                return
            }
            if language == .code(.json) || language == .light(.json) {
                let inComment = line <= validThrough && structured?.inComment(line) == true
                _ = (shown ?? lines[line]).withUnsafeBufferPointer { jsonLine($0, kp.baseAddress, inComment: inComment) }
                return
            }
            guard language == .markdown else { return }
            while states.count <= line {
                var s = states[states.count - 1]
                let at = states.count - 1
                lines[at].withUnsafeBufferPointer { markdown($0, &s, nil) { closes($0, $1, after: at, lines) } }
                states.append(s)
            }
            var s = states[line]
            lines[line].withUnsafeBufferPointer { markdown($0, &s, kp.baseAddress) { closes($0, $1, after: line, lines) } }
            if states.count == line + 1 { states.append(s) }
            block = states[line] == 1 || s == 1
            backed = states[line] == 1 && s == 1   // the code itself: the fences around it get no background, as in IDEA
            if block, let b = self.block(line, lines) {
                if let k = b.tree?.kinds(line - b.first, b.lines), k.count == n {
                    for j in 0..<n { kp[j] = k[j] }
                } else if let lexer = b.lexical, case .lexical(let index) = lexer.light {
                    kp.baseAddress!.update(repeating: 0, count: n)
                    index.color(line - b.first, lines[line], validThrough: lexer.validThrough, into: kp.baseAddress!)
                }
            }
            guard !block, lines[line].contains(124) else { return }
            // Pipes recede in any row that has them, with or without one at the start of the line.
            if MarkdownTable.isDelimiterRow(lines[line]) {
                for j in 0..<n { kp[j] = Kind.marker.rawValue }
            } else {
                for j in 0..<n where lines[line][j] == 124 && kp[j] == 0 && (j == 0 || lines[line][j - 1] != 92) { kp[j] = Kind.marker.rawValue }
                // A table's header row is the one right above the ---|--- row: its cells are bold.
                if line + 1 < lines.count, MarkdownTable.isDelimiterRow(lines[line + 1]) {
                    for j in 0..<n where kp[j] == 0 { kp[j] = Kind.strong.rawValue }
                }
            }
        }
        return backed
    }

    /// Markdown: emphasis opened on `line` and not closed there is closed on a later line of the same paragraph.
    private func closes(_ c: UInt16, _ run: Int, after line: Int, _ lines: TextLines) -> Bool {
        var at = line + 1
        while at < lines.count, at - line <= markdownReach {
            let found: Int? = lines[at].withUnsafeBufferPointer { l in endsParagraph(l) ? -1 : closer(l, c, run) }
            if let found { return found >= 0 }
            at += 1
        }
        return false
    }

    /// Markdown: whether the line is inside a fenced code block (or is one of its fences).
    func isCodeBlock(_ line: Int, _ lines: TextLines) -> Bool {
        guard language == .markdown else { return false }
        while states.count <= line + 1 && states.count <= lines.count {
            var s = states[states.count - 1]
            let at = states.count - 1
            lines[at].withUnsafeBufferPointer { markdown($0, &s, nil) { closes($0, $1, after: at, lines) } }
            states.append(s)
        }
        return states[line] == 1 || (line + 1 < states.count && states[line + 1] == 1)
    }

    /// The fenced block whose code includes `line`; states must be known up to that line.
    private func block(_ line: Int, _ lines: TextLines) -> Block? {
        guard line < states.count, states[line] == 1, !isFence(lines[line]) else { return nil }
        if let b = blocks.first(where: { line >= $0.first && line < $0.end }) { return b }
        var fence = line, end = line
        while states[fence] == 1 { fence -= 1 }
        while end < lines.count && !isFence(lines[end]) { end += 1 }
        let code = TextLines(Array(lines[(fence + 1)..<end]))
        var info = lines[fence].drop { $0 == 32 }
        let mark = info.first
        info = info.drop { $0 == mark || $0 == 32 || $0 == 123 || $0 == 46 }   // ```swift, ``` swift, ```{.swift}
        let name = String(decoding: info.prefix { isLetter($0) || isDigit($0) || $0 == 45 }, as: UTF16.self).lowercased()
        let dialect = LexicalLanguage(name: name)
        let language = dialect?.base ?? CodeLanguage(name: name)
        var tree: SyntaxTree?, lexical: Highlighter?
        if let dialect, code.count < Self.embeddedLineLimit {
            lexical = Highlighter()
            lexical?.onChange = { [weak self] in self?.onChange?() }
            lexical?.setLanguage(.lexical(dialect), lines: code)
        } else if let language, code.count < Self.embeddedLineLimit {
            if QuerySet.isReady(language) {
                tree = SyntaxTree(language: language, lines: code)
                tree?.onParsed = { [weak self] in self?.onChange?() }
            } else if compiling.insert(language).inserted {
                // The first block of a language compiles its query off the main thread, like a first file does.
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    _ = QuerySet.get(language)
                    DispatchQueue.main.async {
                        self?.blocks.removeAll { $0.language == language && $0.tree == nil }
                        self?.onChange?()
                    }
                }
            }
        }
        let b = Block(first: fence + 1, lines: code, language: language, tree: tree, lexical: lexical)
        blocks.append(b)
        return b
    }

    /// Syntax errors of the file itself (not of code blocks in Markdown, which are often fragments on purpose),
    /// in every language there is a grammar for — but two. The SQL and Groovy grammars know only part of what is
    /// written in their languages (MySQL's procedures, Gradle's scripts) and call valid code an error, so
    /// they are not asked.
    func errors(_ lines: TextLines) -> [SyntaxError] {
        guard let tree, lines.count < Self.errorScanLineLimit else { return [] }
        // Tolerate valid dialects and templates that these grammars reject.
        switch language {
        case .code(.sql), .code(.groovy), .code(.http), .code(.nginx), .code(.strings), .code(.wgsl): return []
        default: break
        }
        return tree.errors(lines)
    }

    // MARK: Structure

    /// The tree that knows `line` — the file's, or in Markdown that of the code block around it — with
    /// the line it starts at and the lines it was parsed from.
    private func scope(_ line: Int, _ lines: TextLines) -> (tree: SyntaxTree, first: Int, lines: TextLines)? {
        if let tree { return (tree, 0, lines) }
        guard language == .markdown, line < lines.count, isCodeBlock(line, lines), let b = block(line, lines), let t = b.tree else { return nil }
        return (t, b.first, b.lines)
    }

    private func shift(_ r: (Pos, Pos)?, _ by: Int) -> (Pos, Pos)? {
        r.map { (Pos($0.0.line + by, $0.0.col), Pos($0.1.line + by, $0.1.col)) }
    }

    /// The language of the code on `line`: the file's, or the fenced block's in Markdown.
    func codeLanguage(at line: Int, _ lines: TextLines) -> CodeLanguage? {
        if case .code(let c) = language { return c }
        if case .light(let c) = language { return c }
        if case .lexical(let dialect) = language { return dialect.base }
        guard language == .markdown, line < lines.count, isCodeBlock(line, lines) else { return nil }
        return block(line, lines)?.language
    }

    /// Syntax nodes around a..<b, innermost first.
    func ranges(enclosing a: Pos, _ b: Pos, _ lines: TextLines) -> [(Pos, Pos)] {
        if language == .light(.json), let index = structured, validThrough == lines.count {
            return index.pairs(at: a, lines: lines).compactMap { open, close in
                let end = Pos(close.line, close.col + 1)
                return end >= b ? (open, end) : nil
            }
        }
        guard let s = scope(a.line, lines), b.line - s.first < s.lines.count else { return [] }
        return s.tree.ranges(enclosing: Pos(a.line - s.first, a.col), Pos(b.line - s.first, b.col)).compactMap { shift($0, s.first) }
    }

    func bracketPair(at p: Pos, _ lines: TextLines) -> (Pos, Pos)? {
        if language == .light(.json), let index = structured, validThrough == lines.count {
            guard lines.indices.contains(p.line), p.col >= 0, p.col < lines.length(p.line),
                  [91, 93, 123, 125].contains(lines[p.line][p.col]) else { return nil }
            return index.pairs(at: p, lines: lines).first { $0.0 == p || $0.1 == p }
        }
        guard let s = scope(p.line, lines) else { return nil }
        return shift(s.tree.bracketPair(at: Pos(p.line - s.first, p.col)), s.first)
    }

    /// The names of the tag at p and of the one that closes or opens it (XML, HTML, and such a block in Markdown).
    func tagPair(at p: Pos, _ lines: TextLines) -> (open: (Pos, Pos), close: (Pos, Pos))? {
        guard let s = scope(p.line, lines), let pair = s.tree.tagPair(at: Pos(p.line - s.first, p.col)),
              let open = shift(pair.open, s.first), let close = shift(pair.close, s.first) else { return nil }
        return (open, close)
    }

    func brackets(around p: Pos, _ lines: TextLines) -> (Pos, Pos)? {
        if language == .light(.json), let index = structured, validThrough == lines.count {
            return index.pairs(at: p, lines: lines).first { $0.0 < p }
        }
        guard let s = scope(p.line, lines) else { return nil }
        return shift(s.tree.brackets(around: Pos(p.line - s.first, p.col)), s.first)
    }

    /// The name or the quoted text under p, for Go to Declaration.
    func symbol(at p: Pos, _ lines: TextLines) -> SyntaxTree.Symbol? {
        guard let s = scope(p.line, lines) else { return nil }
        return s.tree.symbol(at: Pos(p.line - s.first, p.col), s.lines)
    }

    func comment(at p: Pos, _ lines: TextLines) -> (Pos, Pos)? {
        guard let s = scope(p.line, lines) else { return nil }
        return shift(s.tree.comment(at: Pos(p.line - s.first, p.col)), s.first)
    }

    func isInert(at p: Pos, _ lines: TextLines) -> Bool {
        if light != nil, lines.indices.contains(p.line), p.col >= 0, p.col < lines.length(p.line) {
            var kinds = [UInt8]()
            tokenize(p.line, lines, &kinds, shown: lines.display(p.line, columns: p.col + 10))
            let kind = kinds[p.col]
            if kind == Kind.key.rawValue, case .lexical = light { return false }  // a member access
            return kind == Kind.string.rawValue || kind == Kind.comment.rawValue || kind == Kind.key.rawValue
        }
        if language == .code(.json), tree == nil, lines.indices.contains(p.line), lines[p.line].indices.contains(p.col) {
            return lines[p.line].withUnsafeBufferPointer { jsonLine($0, nil, inertAt: p.col) }
        }
        guard let s = scope(p.line, lines) else { return false }
        return s.tree.isInert(at: Pos(p.line - s.first, p.col))
    }

    func statement(onLine line: Int, content: Range<Int>, down: Bool, _ lines: TextLines) -> (rows: ClosedRange<Int>, neighbour: ClosedRange<Int>)? {
        guard let s = scope(line, lines), let r = s.tree.statement(onLine: line - s.first, content: content, down: down, lines: s.lines) else { return nil }
        let f = s.first
        return ((r.rows.lowerBound + f)...(r.rows.upperBound + f), (r.neighbour.lowerBound + f)...(r.neighbour.upperBound + f))
    }
}

private func isFence(_ l: [UInt16]) -> Bool {
    var i = 0
    while i < l.count && l[i] == 32 { i += 1 }
    return i + 2 < l.count && (l[i] == 96 || l[i] == 126) && l[i + 1] == l[i] && l[i + 2] == l[i]
}

@inline(__always) private func mark(_ k: Kinds, _ a: Int, _ b: Int, _ kind: Kind) {
    guard let k, a < b else { return }
    (k + a).update(repeating: kind.rawValue, count: b - a)
}

private func isLetter(_ c: UInt16) -> Bool { (c | 0x20) >= 97 && (c | 0x20) <= 122 }
private func isDigit(_ c: UInt16) -> Bool { c >= 48 && c <= 57 }

func colorJSONFragment(_ units: [UInt16], into colors: UnsafeMutablePointer<UInt8>) {
    _ = units.withUnsafeBufferPointer { jsonLine($0, colors) }
}

/// JSON strings cannot cross a line break. Colour just the requested line, even in a JSONL
/// file with millions of records. A bracket inside a string or comment is inert.
@discardableResult
private func jsonLine(_ l: Line, _ k: Kinds, inertAt col: Int = -1, inComment: Bool = false) -> Bool {
    var i = 0
    if inComment {
        while i + 1 < l.count && !(l[i] == 42 && l[i + 1] == 47) { i += 1 }
        i = min(l.count, i + 2)
        mark(k, 0, i, .comment)
        if col >= 0 && col < i { return true }
    }
    while i < l.count {
        let start = i, c = l[i]
        i += 1
        switch c {
        case 34:   // double quote
            var segment = start
            while i < l.count {
                let ch = l[i]
                i += 1
                if ch == 34 { break }
                if ch == 92, i < l.count {
                    mark(k, segment, i - 1, .string)
                    let escape = i - 1
                    i += 1
                    if l[escape + 1] == 117 {
                        let end = min(i + 4, l.count)
                        while i < end, isDigit(l[i]) || (97...102).contains(l[i] | 32) { i += 1 }
                    }
                    mark(k, escape, i, .keyword)
                    segment = i
                }
            }
            if col >= start && col < i { return true }
            var next = i
            while next < l.count, l[next] == 32 || l[next] == 9 || l[next] == 10 || l[next] == 13 { next += 1 }
            let key = next < l.count && l[next] == 58
            mark(k, segment, i, .string)
            if key, let k {
                for j in start..<i where k[j] == Kind.string.rawValue { k[j] = Kind.key.rawValue }
            }
        case 45, 48...57:
            while i < l.count, isDigit(l[i]) || l[i] == 46 || l[i] == 43 || l[i] == 45 || (l[i] | 32) == 101 { i += 1 }
            mark(k, start, i, .number)
        case 116, 102, 110:   // true, false, null
            while i < l.count, isLetter(l[i]) { i += 1 }
            mark(k, start, i, .keyword)
        case 47 where i < l.count && (l[i] == 47 || l[i] == 42):
            if l[i] == 47 { while i < l.count, l[i] != 10, l[i] != 13 { i += 1 } }
            else {
                i += 1
                while i + 1 < l.count && !(l[i] == 42 && l[i + 1] == 47) { i += 1 }
                i = min(l.count, i + 2)
            }
            if col >= start && col < i { return true }
            mark(k, start, i, .comment)
        default: break
        }
        if col >= 0 && i > col { return false }
    }
    return false
}

// MARK: Markdown

/// Markup characters recede (marker); what they mark is styled: headings and **strong** bold, *emphasis*
/// italic, `code` tinted, ~~strike~~ struck through, link text underlined. Code blocks are one kind.
/// Code is styled as IntelliJ IDEA shows it: plain text on a faint fill, green marks around it left off the fill.
/// How many lines emphasis may run over: as far as a closing mark is looked for, and as far back an edit reaches.
private let markdownReach = 30
private let emphasisMarks: [UInt16] = [42, 95, 126, 96]   // the last is no emphasis: a code span runs over lines the same way

/// A line that is not more of the paragraph above it: an empty one, a heading, a fence, a quote, a list item,
/// a table row, a rule.
private func endsParagraph(_ l: Line) -> Bool {
    let n = l.count
    var i = 0
    while i < n && l[i] == 32 { i += 1 }
    if i == n { return true }
    let c = l[i]
    if c == 35 || c == 62 || c == 124 { return true }
    if (c == 96 || c == 126) && i + 2 < n && l[i + 1] == c && l[i + 2] == c { return true }
    if (c == 45 || c == 42 || c == 43) && i + 1 < n && l[i + 1] == 32 { return true }
    if c == 45 || c == 42 || c == 95 {
        var j = i, count = 0
        while j < n && (l[j] == c || l[j] == 32) { if l[j] == c { count += 1 }; j += 1 }
        if j == n && count >= 3 { return true }
    }
    if isDigit(c) {
        var j = i
        while j < n && isDigit(l[j]) { j += 1 }
        if j + 1 < n && (l[j] == 46 || l[j] == 41) && l[j + 1] == 32 { return true }
    }
    return false
}

/// Where on the line emphasis opened above it closes: the index of the closing marks, nil when they are not here.
private func closer(_ l: Line, _ c: UInt16, _ run: Int) -> Int? {
    let n = l.count
    if c == 96 {   // a code span closes on as many backticks as opened it, no more
        var j = 0
        while j < n {
            guard l[j] == 96 else { j += 1; continue }
            var e = j
            while e < n && l[e] == 96 { e += 1 }
            if e - j == run { return j }
            j = e
        }
        return nil
    }
    var j = 1
    while j + run <= n {
        if l[j] == c && l[j - 1] != 32 {
            var e = j
            while e < n && l[e] == c { e += 1 }
            if e - j >= run { return j }
            j = e
        } else { j += 1 }
    }
    return nil
}

/// Emphasis is one kind from mark to mark; the code spans inside it are put back, backticks and all.
private func emphasize(_ l: Line, _ k: Kinds, _ a: Int, _ b: Int, _ kind: Kind) {
    mark(k, a, b, kind)
    var i = a
    while i < b {
        guard l[i] == 96 else { i += 1; continue }
        var r = i
        while r < b && l[r] == 96 { r += 1 }
        let run = r - i
        var j = r, close = -1
        while j < b {
            if l[j] == 96 {
                var e = j
                while e < b && l[e] == 96 { e += 1 }
                if e - j == run { close = e; break }
                j = e
            } else { j += 1 }
        }
        if close < 0 { i = r; continue }
        mark(k, i, r, .string); mark(k, r, close - run, .code); mark(k, close - run, close, .string)
        i = close
    }
}

private func emphasisKind(_ c: UInt16, _ run: Int) -> Kind { c == 126 ? .strike : run == 1 ? .emphasis : run == 2 ? .strong : .strongEmphasis }

/// `state`: 0, 1 inside a code fence, or from 2 on the emphasis left open for the next line (which marks, how many).
/// `ahead` says whether marks opened here and not closed on the line are closed further down the paragraph.
private func markdown(_ l: Line, _ state: inout Int32, _ k: Kinds, _ ahead: (UInt16, Int) -> Bool) {
    let n = l.count
    var i = 0
    var resume = -1   // where the line goes on after emphasis from above has closed
    if state >= 2 {
        let c = emphasisMarks[Int(state - 2) / 3], run = Int(state - 2) % 3 + 1
        state = 0
        if !endsParagraph(l) {
            var first = 0
            while first < n && l[first] == 32 { first += 1 }   // (the indent of a list item's next line is not in the span)
            let code = c == 96
            guard let at = closer(l, c, run) else {
                if code { mark(k, first, n, .code) } else { emphasize(l, k, first, n, emphasisKind(c, run)) }
                state = Int32(2 + emphasisMarks.firstIndex(of: c)! * 3 + run - 1)
                return
            }
            if code { mark(k, first, at, .code) } else { emphasize(l, k, first, at, emphasisKind(c, run)) }
            mark(k, at, at + run, code ? .string : .marker)
            resume = at + run
        }
    }
    while i < n && l[i] == 32 { i += 1 }
    if i + 2 < n && (l[i] == 96 || l[i] == 126) && l[i + 1] == l[i] && l[i + 2] == l[i] {
        // A fence: its marks in the string colour, the language after an opening one in italics.
        var j = i
        while j < n && l[j] == l[i] { j += 1 }
        mark(k, 0, j, .string)
        mark(k, j, n, state == 1 ? .string : .codeInfo)
        state = state == 1 ? 0 : 1
        return
    }
    if state == 1 { mark(k, 0, n, .codeBlock); return }
    if i == n { return }
    let c0 = l[i]
    if c0 == 35 {
        var j = i
        while j < n && l[j] == 35 { j += 1 }
        if j - i <= 6 && (j == n || l[j] == 32) { mark(k, i, j, .marker); mark(k, j, n, .heading); return }
    }
    if c0 == 62 { mark(k, i, i + 1, .marker); mark(k, i + 1, n, .quote); return }
    // A table row: the pipes (and the whole ---|--- row) recede, the cells keep their inline styling.
    let tableRow = c0 == 124, rowStart = i   // i moves on below; the deferred pass needs where the row began
    if tableRow {
        var j = i
        while j < n && (l[j] == 124 || l[j] == 45 || l[j] == 58 || l[j] == 32) { j += 1 }
        if j == n { mark(k, i, n, .marker); return }
    }
    defer {
        if tableRow, let k {
            for j in rowStart..<n where l[j] == 124 && k[j] == 0 && (j == 0 || l[j - 1] != 92) { k[j] = Kind.marker.rawValue }
        }
    }
    if c0 == 45 || c0 == 42 || c0 == 95 {   // --- *** ___ : a rule
        var j = i, count = 0
        while j < n && (l[j] == c0 || l[j] == 32) { if l[j] == c0 { count += 1 }; j += 1 }
        if j == n && count >= 3 { mark(k, i, n, .marker); return }
    }
    var listed = false
    if resume >= 0 {
        i = resume
    } else if (c0 == 45 || c0 == 42 || c0 == 43) && i + 1 < n && l[i + 1] == 32 {
        mark(k, i, i + 1, .keyword); i += 2; listed = true
    } else if isDigit(c0) {
        var j = i
        while j < n && isDigit(l[j]) { j += 1 }
        if j + 1 < n && (l[j] == 46 || l[j] == 41) && l[j + 1] == 32 { mark(k, i, j + 1, .keyword); i = j + 2; listed = true }
    }
    if listed && i + 2 < n && l[i] == 91 && l[i + 2] == 93 && (l[i + 1] == 32 || l[i + 1] | 0x20 == 120) {   // [ ] or [x]
        mark(k, i, i + 3, l[i + 1] == 32 ? .marker : .keyword); i += 3
    }
    while i < n {
        let c = l[i]
        if c == 92 { i += 2; continue }
        if c == 96 {
            var r = i
            while r < n && l[r] == 96 { r += 1 }
            let run = r - i
            var j = r, close = -1
            while j < n {
                if l[j] == 96 {
                    var e = j
                    while e < n && l[e] == 96 { e += 1 }
                    if e - j == run { close = e; break }
                    j = e
                } else { j += 1 }
            }
            if close < 0 {
                if run <= 3, r < n, !tableRow, ahead(96, run) {   // closed further down the paragraph
                    mark(k, i, r, .string); mark(k, r, n, .code)
                    state = Int32(2 + 3 * 3 + run - 1)
                    return
                }
                i = r; continue
            }
            // The backticks stand outside the fill, in the string colour; the code between them is plain text on it.
            mark(k, i, r, .string); mark(k, r, close - run, .code); mark(k, close - run, close, .string)
            i = close
            continue
        }
        if (c == 42 || c == 95 || c == 126) && !(c == 95 && i > 0 && (isLetter(l[i - 1]) || isDigit(l[i - 1]))) {
            var r = i
            while r < n && l[r] == c { r += 1 }
            let run = c == 126 ? 2 : min(r - i, 3)
            var close = -1
            if r - i >= run && r < n && l[r] != 32 {
                var j = r + 1
                while j + run <= n {
                    if l[j] == c && l[j - 1] != 32 {
                        var e = j
                        while e < n && l[e] == c { e += 1 }
                        if e - j >= run { close = j + run; break }
                        j = e
                    } else { j += 1 }
                }
            }
            if close < 0 {
                // Not closed on this line: it may be further down the paragraph, and then the rest of the line is in it.
                if r - i >= run, r < n, l[r] != 32, !tableRow, ahead(c, run) {
                    mark(k, i, i + run, .marker); emphasize(l, k, i + run, n, emphasisKind(c, run))
                    state = Int32(2 + emphasisMarks.firstIndex(of: c)! * 3 + run - 1)
                    return
                }
                i = r; continue
            }
            mark(k, i, i + run, .marker); mark(k, close - run, close, .marker)
            emphasize(l, k, i + run, close - run, emphasisKind(c, run))
            i = close
            continue
        }
        if c == 91 {   // [text](url), also after the ! of an image
            var j = i + 1
            while j < n && l[j] != 93 { j += 1 }
            if j + 1 < n && l[j + 1] == 40 {
                var e = j + 2
                while e < n && l[e] != 41 { e += 1 }
                if e < n {
                    mark(k, i, i + 1, .marker); mark(k, i + 1, j, .link); mark(k, j, j + 2, .marker)
                    mark(k, j + 2, e, .comment); mark(k, e, e + 1, .marker)
                    i = e + 1
                    continue
                }
            }
        }
        if c == 104 && i + 7 < n && (i == 0 || !isLetter(l[i - 1])) && l[i + 1] == 116 && l[i + 2] == 116 && l[i + 3] == 112 {
            var j = i + 4
            if l[j] == 115 { j += 1 }
            if j + 2 < n && l[j] == 58 && l[j + 1] == 47 && l[j + 2] == 47 {
                while j < n && l[j] != 32 && l[j] != 41 && l[j] != 62 { j += 1 }
                mark(k, i, j, .link); i = j
                continue
            }
        }
        i += 1
    }
}
