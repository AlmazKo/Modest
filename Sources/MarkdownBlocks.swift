import Foundation

/// A piece of a line of Markdown, as it reads: its text without the markup, and what the markup said of it.
struct MarkdownInline: Equatable {
    var text: String
    var bold = false, italic = false, code = false, strike = false
    /// Where a link leads.
    var link: String?
    /// A picture in the middle of a line: where it is; `text` is its alt text, `link` where the picture leads as a link's text.
    var picture: String?
    /// A footnote's mark: `text` is its number, `link` the note.
    var note = false
    /// HTML: not laid out as HTML, only coloured as the editor colours it — which part of a tag this is.
    var tag: MarkdownTag?
    /// `link` is a file named in the text, as agents name them — "@AGENTS.md", "Sources/Page.swift:120:7": a link
    /// only when the file is there (the page looks beside it and in the folders above).
    var file = false
}

enum MarkdownTag: Equatable { case name, attribute, value, comment }

/// GitHub's alerts: a quote whose first line is "[!NOTE]" and the like.
enum MarkdownAlert: String, CaseIterable, Equatable {
    case note, tip, important, warning, caution
    var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

/// A footnote, as it stands at the page's foot: its label, and what it says (a link back to where it was referred to last in it).
struct MarkdownFootnote: Equatable {
    var label: String
    var blocks: [MarkdownBlock]
}

enum MarkdownAlignment: Equatable { case left, center, right }

struct MarkdownItem: Equatable {
    /// A task's box: ticked or not; nil — a plain item.
    var task: Bool?
    var blocks: [MarkdownBlock]
}

/// A Markdown file as the page shows it: one block after another, each knowing the line of the file it began on.
indirect enum MarkdownBlock: Equatable {
    case heading(level: Int, text: [MarkdownInline], line: Int)
    case paragraph([MarkdownInline], line: Int)
    case code(language: String, lines: [String], line: Int)
    case quote([MarkdownBlock], line: Int)
    case list(ordered: Bool, start: Int, items: [MarkdownItem], line: Int)
    case rule(line: Int)
    case table(header: [[MarkdownInline]], alignment: [MarkdownAlignment], rows: [[[MarkdownInline]]], line: Int)
    case image(alt: String, path: String, line: Int)
    case alert(MarkdownAlert, [MarkdownBlock], line: Int)
    /// The notes referred to, in the order they were first referred to; `line`: where the first of them is written.
    case footnotes([MarkdownFootnote], line: Int)

    var line: Int {
        switch self {
        case .heading(_, _, let l), .paragraph(_, let l), .code(_, _, let l), .quote(_, let l), .list(_, _, _, let l), .rule(let l),
             .table(_, _, _, let l), .image(_, _, let l), .alert(_, _, let l), .footnotes(_, let l): return l
        }
    }
}

/// Markdown read into blocks, for the page a Markdown file is shown as. Not the tree the highlighter keeps: that one
/// answers "what colour is this character", this one "what is on the page" — a paragraph's lines joined, a list's
/// items nested, a table's cells apart. CommonMark's everyday part with its reference links, and GitHub's tables,
/// tasks, strikethrough, footnotes and alerts. HTML is left as the text it is, its tags marked to be coloured.
enum MarkdownParser {
    private typealias Line = (text: String, number: Int)

    /// What the whole file says that its parts refer to: the reference links' addresses, the footnotes and the order
    /// they are first referred to in — which numbers them.
    private final class Context {
        var links = [String: String]()
        var notes = [String: [Line]]()
        var order = [String]()

        func number(of label: String) -> Int? {
            guard notes[label] != nil else { return nil }
            if let at = order.firstIndex(of: label) { return at + 1 }
            order.append(label)
            return order.count
        }
    }

    static func parse(_ text: [String]) -> [MarkdownBlock] {
        var lines: [Line] = text.enumerated().map { (text: $0.element, number: $0.offset) }
        var front = [MarkdownBlock]()
        // What a file begins with between two "---": its front matter, shown as the YAML it is.
        if let first = lines.first, trimmed(first.text) == "---",
           let end = lines.dropFirst().firstIndex(where: { ["---", "..."].contains(trimmed($0.text)) }) {
            front = [.code(language: "yaml", lines: lines[1..<end].map(\.text), line: 0)]
            lines = Array(lines[(end + 1)...])
        }
        let context = Context()
        gather(&lines, context)
        var out = front + blocks(lines, context)
        // The notes, numbered as they were first referred to — a note's own text may refer to one more, numbered after.
        var notes = [MarkdownFootnote](), k = 0
        while k < context.order.count {
            let label = context.order[k], written = context.notes[label] ?? []
            var body = blocks(written, context)
            let back = MarkdownInline(text: "\u{21A9}\u{FE0E}", link: "#fnref-" + label)   // ↩, as a letter and not a picture
            if case .paragraph(let text, let line)? = body.last { body[body.count - 1] = .paragraph(text + [MarkdownInline(text: " "), back], line: line) }
            else { body.append(.paragraph([back], line: written.first?.number ?? 0)) }
            notes.append(MarkdownFootnote(label: label, blocks: body))
            k += 1
        }
        if let first = context.order.first { out.append(.footnotes(notes, line: context.notes[first]?.first?.number ?? 0)) }
        return out
    }

    /// The definitions are not where they stand: a reference link's address and a footnote's text are taken out of
    /// the lines (left blank, so the lines keep their numbers) and kept for what refers to them. One stands where a
    /// paragraph cannot go on: at the start, after a blank line, a heading or another definition; not in code.
    private static func gather(_ lines: inout [Line], _ context: Context) {
        var k = 0, open: (mark: Character, count: Int)?, free = true
        while k < lines.count {
            let t = lines[k].text
            if let f = open {
                if let close = fence(t), close.mark == f.mark, close.count >= f.count, close.info.isEmpty { open = nil }
                k += 1; free = false; continue
            }
            if let f = fence(t) { open = (f.mark, f.count); k += 1; free = false; continue }
            if free, let note = footnoteDefinition(t) {
                // Its text: the rest of the line, and what is indented under it or goes on lazily, as an item's does.
                var body: [Line] = [(note.text, lines[k].number)]
                lines[k].text = ""
                var j = k + 1
                while j < lines.count {
                    let s = lines[j].text
                    if blank(s) {
                        var m = j + 1
                        while m < lines.count, blank(lines[m].text) { m += 1 }
                        guard m < lines.count, indent(lines[m].text) >= 4 else { break }
                        body.append(("", lines[j].number))
                    } else if indent(s) >= 4 {
                        body.append((strip(s, 4), lines[j].number))
                    } else if let last = body.last, !blank(last.text), !startsBlock(s), footnoteDefinition(s) == nil, reference(s) == nil {
                        body.append((trimmed(s), lines[j].number))
                    } else { break }
                    lines[j].text = ""
                    j += 1
                }
                let label = normal(note.label)
                if context.notes[label] == nil { context.notes[label] = body }
                k = j; free = true
                continue
            }
            if free, let link = reference(t) {
                let label = normal(link.label)
                if context.links[label] == nil { context.links[label] = link.destination }   // the first of the same name counts
                lines[k].text = ""
                k += 1; free = true
                continue
            }
            free = blank(t) || heading(t) != nil || rule(t)
            k += 1
        }
    }

    /// A label as it is matched: case and runs of white space do not count.
    private static func normal(_ label: String) -> String { label.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    private static let referencePattern = try! NSRegularExpression(
        pattern: #"^ {0,3}\[((?:[^\[\]\\]|\\.)+)\]:[ \t]*(?:<([^<>]*)>|(\S+))(?:[ \t]+(?:"[^"]*"|'[^']*'|\([^()]*\)))?[ \t]*$"#)
    private static let footnotePattern = try! NSRegularExpression(pattern: #"^ {0,3}\[\^([^\]\s]+)\]:[ \t]*(.*)$"#)

    /// "[label]: address "title"" — a reference link's definition.
    private static func reference(_ s: String) -> (label: String, destination: String)? {
        guard strip(s, 3).hasPrefix("["), !strip(s, 3).hasPrefix("[^") else { return nil }
        let ns = s as NSString
        guard let m = referencePattern.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let destination = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)) : ns.substring(with: m.range(at: 3))
        return (ns.substring(with: m.range(at: 1)), destination)
    }

    /// "[^label]: text" — a footnote's definition and the first line of its text.
    private static func footnoteDefinition(_ s: String) -> (label: String, text: String)? {
        guard strip(s, 3).hasPrefix("[^") else { return nil }
        let ns = s as NSString
        guard let m = footnotePattern.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (ns.substring(with: m.range(at: 1)), ns.substring(with: m.range(at: 2)))
    }

    // MARK: Blocks

    private static func blocks(_ lines: [Line], _ context: Context, depth: Int = 0) -> [MarkdownBlock] {
        if depth >= 64, let first = lines.first {
            return [.code(language: "", lines: lines.map(\.text), line: first.number)]
        }
        var out = [MarkdownBlock](), i = 0
        let n = lines.count
        while i < n {
            let s = lines[i].text, number = lines[i].number
            if blank(s) { i += 1; continue }
            if trimmed(s).hasPrefix("<!--") {   // a comment: not on the page
                while i < n, !lines[i].text.contains("-->") { i += 1 }
                i += 1
                continue
            }
            if let f = fence(s) {
                var body = [String]()
                i += 1
                while i < n {
                    if let close = fence(lines[i].text), close.mark == f.mark, close.count >= f.count, close.info.isEmpty { i += 1; break }
                    body.append(strip(lines[i].text, f.indent))
                    i += 1
                }
                out.append(.code(language: f.info, lines: body, line: number))
                continue
            }
            if let h = heading(s) {
                out.append(.heading(level: h.level, text: inline(h.text, context), line: number))
                i += 1
                continue
            }
            if rule(s) { out.append(.rule(line: number)); i += 1; continue }
            if quoted(s) != nil {
                var body = [Line]()
                while i < n {
                    if let inner = quoted(lines[i].text) { body.append((inner, lines[i].number)) }
                    else if !blank(lines[i].text), !startsBlock(lines[i].text), let last = body.last, !blank(last.text) { body.append(lines[i]) }   // a paragraph going on without its ">"
                    else { break }
                    i += 1
                }
                if let first = body.first, let kind = alert(first.text) { out.append(.alert(kind, blocks(Array(body.dropFirst()), context, depth: depth + 1), line: number)) }
                else { out.append(.quote(blocks(body, context, depth: depth + 1), line: number)) }
                continue
            }
            if let first = marker(s) {
                var items = [MarkdownItem]()
                while i < n, let m = marker(lines[i].text), m.indent == first.indent, m.ordered == first.ordered, !rule(lines[i].text) {
                    var body: [Line] = [(m.content, lines[i].number)]
                    let inside = m.indent + m.width
                    i += 1
                    while i < n {
                        let t = lines[i].text
                        if blank(t) {   // a blank line is the item's when what follows is indented under it
                            var j = i + 1
                            while j < n, blank(lines[j].text) { j += 1 }
                            guard j < n, indent(lines[j].text) >= inside else { break }
                            body.append(("", lines[i].number))
                        } else if indent(t) >= inside {
                            body.append((strip(t, inside), lines[i].number))
                        } else if indent(t) > m.indent, marker(t) != nil {   // a list under it, indented less than its text
                            body.append((strip(t, indent(t)), lines[i].number))
                        } else if marker(t) != nil || startsBlock(t) {
                            break
                        } else if let last = body.last, !blank(last.text) {   // its paragraph going on, unindented
                            body.append((trimmed(t), lines[i].number))
                        } else { break }
                        i += 1
                    }
                    var task: Bool?
                    for (box, done) in [("[ ] ", false), ("[x] ", true), ("[X] ", true)] where body[0].text.hasPrefix(box) {
                        task = done
                        body[0].text = String(body[0].text.dropFirst(4))
                    }
                    items.append(MarkdownItem(task: task, blocks: blocks(body, context, depth: depth + 1)))
                    var j = i   // blank lines between two items do not end the list
                    while j < n, blank(lines[j].text) { j += 1 }
                    if j < n, let next = marker(lines[j].text), next.indent == first.indent, next.ordered == first.ordered { i = j }
                }
                out.append(.list(ordered: first.ordered, start: first.number, items: items, line: number))
                continue
            }
            if s.contains("|"), i + 1 < n, let alignment = delimiter(lines[i + 1].text), cells(s).count == alignment.count {
                let header = cells(s).map { inline($0, context) }
                var rows = [[[MarkdownInline]]]()
                i += 2
                while i < n, !blank(lines[i].text), lines[i].text.contains("|") {
                    var row = cells(lines[i].text).map { inline($0, context) }
                    while row.count < alignment.count { row.append([]) }
                    rows.append(Array(row.prefix(alignment.count)))
                    i += 1
                }
                out.append(.table(header: header, alignment: alignment, rows: rows, line: number))
                continue
            }
            if indent(s) >= 4 {   // indented by four: code
                var body = [String]()
                while i < n {
                    if indent(lines[i].text) >= 4, !blank(lines[i].text) { body.append(strip(lines[i].text, 4)) }
                    else if blank(lines[i].text), i + 1 < n, indent(lines[i + 1].text) >= 4, !blank(lines[i + 1].text) { body.append("") }
                    else { break }
                    i += 1
                }
                out.append(.code(language: "", lines: body, line: number))
                continue
            }
            // A paragraph: its lines up to a blank one, or to one that begins something else.
            var text = "", level = 0
            while i < n, !blank(lines[i].text) {
                let t = lines[i].text
                if !text.isEmpty {
                    let under = trimmed(t)
                    if !under.isEmpty, under.allSatisfy({ $0 == "=" }) { level = 1; i += 1; break }   // a heading underlined
                    if under.count >= 2, under.allSatisfy({ $0 == "-" }) { level = 2; i += 1; break }
                    if startsBlock(t) || (t.contains("|") && i + 1 < n && delimiter(lines[i + 1].text) != nil) { break }
                }
                let hard = t.hasSuffix("  ") || t.hasSuffix("\\")
                var piece = trimmed(t)
                if piece.hasSuffix("\\") { piece.removeLast() }
                text += (text.isEmpty ? "" : text.hasSuffix("\n") ? "" : " ") + piece + (hard ? "\n" : "")
                i += 1
            }
            if text.hasSuffix("\n") { text.removeLast() }
            if level > 0 { out.append(.heading(level: level, text: inline(text, context), line: number)) }
            else if let picture = picture(text, context) { out.append(.image(alt: picture.alt, path: picture.path, line: number)) }
            else { out.append(.paragraph(inline(text, context), line: number)) }
        }
        return out
    }

    private static func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces) }
    private static func blank(_ s: String) -> Bool { s.allSatisfy { $0 == " " || $0 == "\t" } }

    /// Leading whitespace in columns: a tab goes to the next stop of four.
    private static func indent(_ s: String) -> Int {
        var n = 0
        for c in s {
            if c == " " { n += 1 } else if c == "\t" { n += 4 - n % 4 } else { break }
        }
        return n
    }

    /// Without up to `columns` of its leading whitespace.
    private static func strip(_ s: String, _ columns: Int) -> String {
        var n = 0, i = s.startIndex
        while i < s.endIndex, n < columns, s[i] == " " || s[i] == "\t" {
            n += s[i] == "\t" ? 4 - n % 4 : 1
            i = s.index(after: i)
        }
        return String(s[i...])
    }

    private static func fence(_ s: String) -> (mark: Character, count: Int, indent: Int, info: String)? {
        let t = trimmed(s)
        guard indent(s) < 4, let mark = t.first, mark == "`" || mark == "~" else { return nil }
        let count = t.prefix { $0 == mark }.count
        guard count >= 3 else { return nil }
        let info = trimmed(String(t.dropFirst(count)))
        if mark == "`", info.contains("`") { return nil }   // (`code` on a line of its own is no fence)
        return (mark, count, indent(s), info.split(separator: " ").first.map(String.init) ?? "")
    }

    private static func heading(_ s: String) -> (level: Int, text: String)? {
        let t = trimmed(s)
        let level = t.prefix { $0 == "#" }.count
        guard indent(s) < 4, (1...6).contains(level) else { return nil }
        let rest = t.dropFirst(level)
        guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }
        var text = trimmed(String(rest))
        // Closing #s, set off by a space, are not of the heading.
        let closing = text.reversed().prefix { $0 == "#" }.count
        if closing > 0, closing == text.count || text.dropLast(closing).last == " " { text = trimmed(String(text.dropLast(closing))) }
        return (level, text)
    }

    private static func rule(_ s: String) -> Bool {
        let t = s.filter { $0 != " " && $0 != "\t" }
        guard indent(s) < 4, t.count >= 3, let mark = t.first, "-*_".contains(mark) else { return false }
        return t.allSatisfy { $0 == mark }
    }

    /// What a quoted line says, without its ">" and the space after it; nil — not a quoted line.
    private static func quoted(_ s: String) -> String? {
        guard indent(s) < 4 else { return nil }
        let t = strip(s, 3)
        guard t.hasPrefix(">") else { return nil }
        let rest = t.dropFirst()
        return String(rest.first == " " ? rest.dropFirst() : rest)
    }

    /// A list item's marker: where it stands, how many columns it and its space take, and what follows.
    private static func marker(_ s: String) -> (indent: Int, width: Int, ordered: Bool, number: Int, content: String)? {
        let t = strip(s, .max), lead = indent(s)
        guard let first = t.first else { return nil }
        var width = 0, ordered = false, number = 1
        if "-*+".contains(first) { width = 1 }
        else if first.isASCII, first.isNumber {
            let digits = t.prefix { $0.isASCII && $0.isNumber }
            let after = t.dropFirst(digits.count)
            guard digits.count <= 9, let mark = after.first, mark == "." || mark == ")" else { return nil }
            width = digits.count + 1
            ordered = true
            number = Int(digits) ?? 1
        } else { return nil }
        let rest = t.dropFirst(width)
        guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }
        let spaces = min(max(indent(String(rest)), 1), 4)
        let gap = rest.isEmpty || blank(String(rest)) || spaces > 4 ? 1 : spaces
        return (lead, width + gap, ordered, number, strip(String(rest), gap))
    }

    /// Whether a line begins a block of another kind, and so ends the paragraph above it.
    private static func startsBlock(_ s: String) -> Bool {
        if heading(s) != nil || fence(s) != nil || quoted(s) != nil || rule(s) { return true }
        if let m = marker(s) { return !m.content.isEmpty && (!m.ordered || m.number == 1) }
        return false
    }

    /// A table's row cut at its pipes — not those inside `code`, nor one after a backslash.
    private static func cells(_ s: String) -> [String] {
        var out = [String](), cell = "", code = false, escaped = false
        for c in trimmed(s) {
            if escaped { cell.append(c == "|" ? "|" : "\\" + String(c)); escaped = false; continue }
            if c == "\\" { escaped = true; continue }
            if c == "`" { code.toggle() }
            if c == "|", !code { out.append(cell); cell = "" } else { cell.append(c) }
        }
        out.append(cell)
        if trimmed(s).hasPrefix("|") { out.removeFirst() }
        if trimmed(s).hasSuffix("|"), !out.isEmpty { out.removeLast() }
        return out.map(trimmed)
    }

    /// The line under a table's header — dashes between pipes, a colon where a column is set to a side.
    private static func delimiter(_ s: String) -> [MarkdownAlignment]? {
        guard s.contains("-"), s.contains("|") || trimmed(s).allSatisfy({ "-: ".contains($0) }) else { return nil }
        var out = [MarkdownAlignment]()
        for cell in cells(s) {
            let dashes = cell.filter { $0 == "-" }.count
            guard dashes >= 1, cell.allSatisfy({ $0 == "-" || $0 == ":" }) else { return nil }
            out.append(cell.hasPrefix(":") && cell.hasSuffix(":") ? .center : cell.hasSuffix(":") ? .right : .left)
        }
        return out.isEmpty ? nil : out
    }

    /// GitHub's alert a quote's first line names: "[!NOTE]", alone on it.
    private static func alert(_ s: String) -> MarkdownAlert? {
        let t = trimmed(s)
        guard t.hasPrefix("[!"), t.hasSuffix("]") else { return nil }
        return MarkdownAlert(rawValue: t.dropFirst(2).dropLast().lowercased())
    }

    /// A paragraph that is one picture and nothing else — alone, or as a link's whole text.
    private static func picture(_ text: String, _ context: Context) -> (alt: String, path: String)? {
        let c = Array(text)
        var from = 0
        if c.first == "[", c.count > 1, c[1] == "!" { from = 1 }
        guard from < c.count, c[from] == "!", from + 1 < c.count, c[from + 1] == "[",
              let found = target(c, from + 1, context), !found.destination.isEmpty else { return nil }
        if from == 0 { return found.end == c.count ? (found.label, found.destination) : nil }
        guard found.end < c.count, c[found.end] == "]", c.last == ")" else { return nil }
        return (found.label, found.destination)
    }

    // MARK: Inlines

    /// A line's pieces, with no definitions to refer to.
    static func inline(_ text: String) -> [MarkdownInline] { inline(text, Context()) }

    private static func inline(_ text: String, _ context: Context) -> [MarkdownInline] {
        var out = [MarkdownInline]()
        scan(Array(text), MarkdownInline(text: ""), context, &out)
        var merged = [MarkdownInline]()
        // Pieces alike side by side are one; a picture and a footnote's mark each stay on their own.
        func alike(_ a: MarkdownInline, _ b: MarkdownInline) -> Bool {
            var a = a, b = b
            a.text = ""; b.text = ""
            return a == b && a.picture == nil && !a.note
        }
        for piece in out where !piece.text.isEmpty {
            if let last = merged.last, alike(last, piece) { merged[merged.count - 1].text += piece.text } else { merged.append(piece) }
        }
        return merged
    }

    private static func scan(_ c: [Character], _ base: MarkdownInline, _ context: Context, _ out: inout [MarkdownInline], depth: Int = 0) {
        if depth >= 64 {
            var literal = base
            literal.text = String(c)
            out.append(literal)
            return
        }
        var i = 0, plain = ""
        func flush(_ out: inout [MarkdownInline]) {
            guard !plain.isEmpty else { return }
            var piece = base
            piece.text = plain
            out.append(piece)
            plain = ""
        }
        func word(_ ch: Character) -> Bool { ch.isLetter || ch.isNumber }
        while i < c.count {
            let ch = c[i]
            if ch == "\\", i + 1 < c.count, c[i + 1].isASCII, c[i + 1].isPunctuation || c[i + 1].isSymbol {
                plain.append(c[i + 1])
                i += 2
                continue
            }
            if ch == "`" {
                var n = 0
                while i + n < c.count, c[i + n] == "`" { n += 1 }
                var j = i + n, close = -1
                while j < c.count {   // the next run of as many backticks closes it
                    if c[j] == "`" {
                        var m = 0
                        while j + m < c.count, c[j + m] == "`" { m += 1 }
                        if m == n { close = j; break }
                        j += m
                    } else { j += 1 }
                }
                if close < 0 { plain += String(repeating: "`", count: n); i += n; continue }
                flush(&out)
                var body = String(c[(i + n)..<close])
                if body.hasPrefix(" "), body.hasSuffix(" "), body.contains(where: { $0 != " " }) { body = String(body.dropFirst().dropLast()) }
                var piece = base
                piece.text = body
                piece.code = true
                if base.link == nil, fileReference(Array(body)) { piece.link = body; piece.file = true }   // `Page.swift:120`
                out.append(piece)
                i = close + n
                continue
            }
            if ch == "[", i + 1 < c.count, c[i + 1] == "^", let close = c[(i + 2)...].firstIndex(of: "]"), close > i + 2,
               let number = context.number(of: normal(String(c[(i + 2)..<close]))) {   // a footnote's mark: its number
                flush(&out)
                var piece = base
                piece.text = "\(number)"
                piece.note = true
                piece.link = "#fn-" + normal(String(c[(i + 2)..<close]))
                out.append(piece)
                i = close + 1
                continue
            }
            if ch == "!", i + 1 < c.count, c[i + 1] == "[", let found = target(c, i + 1, context) {
                flush(&out)
                var piece = base
                piece.text = found.label.isEmpty ? found.destination : found.label
                piece.picture = found.destination
                out.append(piece)
                i = found.end
                continue
            }
            if ch == "[", let found = target(c, i, context) {
                flush(&out)
                var inner = base
                inner.link = found.destination
                scan(Array(found.label), inner, context, &out, depth: depth + 1)
                i = found.end
                continue
            }
            if ch == "<", let j = c[i...].firstIndex(of: ">") {
                let inside = String(c[(i + 1)..<j])
                if ["http://", "https://", "mailto:"].contains(where: inside.hasPrefix), !inside.contains(" ") {
                    flush(&out)
                    var piece = base
                    piece.text = inside
                    piece.link = inside
                    out.append(piece)
                    i = j + 1
                    continue
                }
                if ["br", "br/", "br /"].contains(inside.lowercased()) { plain.append("\n"); i = j + 1; continue }
            }
            if ch == "<", let found = tag(c, i) {   // HTML: as written, its parts coloured
                flush(&out)
                for (text, part) in found.pieces {
                    var piece = base
                    piece.text = text
                    piece.tag = part
                    out.append(piece)
                }
                i = found.end
                continue
            }
            if base.link == nil, i == 0 || c[i - 1].isWhitespace || "([".contains(c[i - 1]), let found = named(c, i) {   // "@AGENTS.md", "Page.swift:120"
                flush(&out)
                var piece = base
                piece.text = String(c[i..<found.end])
                piece.link = found.path
                piece.file = true
                out.append(piece)
                i = found.end
                continue
            }
            if ch == "h", i == 0 || !word(c[i - 1]) {   // an address written out is a link to itself
                let rest = String(c[i...].prefix(8))
                if rest.hasPrefix("http://") || rest.hasPrefix("https://") {
                    var j = i
                    while j < c.count, !c[j].isWhitespace, !"<>\"'`".contains(c[j]) { j += 1 }
                    while j > i, ".,;:!?)".contains(c[j - 1]) { j -= 1 }
                    if j - i > 8 {
                        flush(&out)
                        var piece = base
                        piece.text = String(c[i..<j])
                        piece.link = piece.text
                        out.append(piece)
                        i = j
                        continue
                    }
                }
            }
            if ch == "*" || ch == "_" || ch == "~" {
                var n = 0
                while i + n < c.count, c[i + n] == ch { n += 1 }
                let opens = i + n < c.count && !c[i + n].isWhitespace && (ch != "_" || i == 0 || !word(c[i - 1]))
                var done = false
                if opens, ch != "~" || n >= 2 {
                    for length in (ch == "~" ? [2] : [3, 2, 1]) where length <= n && !done {
                        // The run of the same length that closes it: after a character, not before a letter for "_".
                        var j = i + n, close = -1
                        while j < c.count {
                            guard c[j] == ch else { j += c[j] == "\\" ? 2 : 1; continue }
                            var m = 0
                            while j + m < c.count, c[j + m] == ch { m += 1 }
                            let ends = !c[j - 1].isWhitespace && (ch != "_" || j + m >= c.count || !word(c[j + m]))
                            if ends, m == length || (m > length && length > 1) { close = j + m - length; break }
                            j += m
                        }
                        guard close >= 0 else { continue }
                        flush(&out)
                        var inner = base
                        if ch == "~" { inner.strike = true }
                        else {
                            if length != 1 { inner.bold = true }
                            if length != 2 { inner.italic = true }
                        }
                        scan(Array(c[(i + length + (n - length))..<close]), inner, context, &out, depth: depth + 1)
                        i = close + length
                        done = true
                    }
                }
                if !done { plain += String(repeating: String(ch), count: n); i += n }
                continue
            }
            if ch == "&", let j = c[i...].prefix(34).firstIndex(of: ";"), j > i + 1, let entity = MarkdownEntities.character(String(c[(i + 1)..<j])) {
                plain += entity
                i = j + 1
                continue
            }
            plain.append(ch)
            i += 1
        }
        flush(&out)
    }

    /// A link's text from the "[" at `at` and where it leads: written out after it — "(address)" — or named —
    /// "[name]", "[]" or nothing, a name the file defines. nil — neither.
    private static func target(_ c: [Character], _ at: Int, _ context: Context) -> (label: String, destination: String, end: Int)? {
        if let found = bracket(c, at) { return found }
        guard !context.links.isEmpty else { return nil }
        var depth = 0, j = at
        while j < c.count {
            if c[j] == "\\" { j += 2; continue }
            if c[j] == "[" { depth += 1 } else if c[j] == "]" { depth -= 1; if depth == 0 { break } }
            j += 1
        }
        guard j < c.count else { return nil }
        let label = String(c[(at + 1)..<j])
        if j + 1 < c.count, c[j + 1] == "[", let close = c[(j + 2)...].firstIndex(of: "]") {
            let name = String(c[(j + 2)..<close])
            if let found = context.links[normal(name.isEmpty ? label : name)] { return (label, found, close + 1) }
            return nil
        }
        guard let found = context.links[normal(label)] else { return nil }
        return (label, found, j + 1)
    }

    /// A file named in prose from `at`, a word's start: "@path" — Claude Code's import, which must have a dot or a
    /// slash in it — or "path:line[:column]" and "folder/name.ext". What it names, and where the name ends (a full stop
    /// or a bracket after it is the sentence's). nil — not a file's name.
    private static func named(_ c: [Character], _ at: Int) -> (path: String, end: Int)? {
        func pathy(_ ch: Character) -> Bool { ch.isLetter || ch.isNumber || "_./~+-".contains(ch) }
        let mention = c[at] == "@"
        var j = mention ? at + 1 : at
        guard j < c.count, pathy(c[j]) else { return nil }
        while j < c.count, pathy(c[j]) { j += 1 }
        var name = Array(c[(mention ? at + 1 : at)..<j])
        if name.first == "~", name.count > 1, name[1] != "/" { return nil }   // ~~struck~~, not a home folder
        if let first = name.first, first == "_", name.last == "_" { return nil }   // _emphasis_
        var end = j
        if !mention, j + 1 < c.count, c[j] == ":", c[j + 1].isASCII, c[j + 1].isNumber {   // ":line", ":line:column"
            var k = j + 1
            while k < c.count, c[k].isASCII, c[k].isNumber { k += 1 }
            if k + 1 < c.count, c[k] == ":", c[k + 1].isASCII, c[k + 1].isNumber {
                k += 1
                while k < c.count, c[k].isASCII, c[k].isNumber { k += 1 }
            }
            guard k == c.count || !(c[k].isLetter || c[k].isNumber) else { return nil }
            end = k
        } else {
            while let last = name.last, ".-".contains(last) { name.removeLast(); end -= 1 }   // the sentence's full stop
            guard mention ? name.contains(where: { $0 == "." || $0 == "/" }) : name.contains("/") && extended(name) else { return nil }
        }
        guard extended(name) || mention, name.contains(where: \.isLetter) else { return nil }
        return (String(c[(mention ? at + 1 : at)..<end]), end)
    }

    /// The last part of a path has a name and an extension: "Page.swift", not "a." or ".".
    private static func extended(_ name: [Character]) -> Bool {
        let last = name.split(separator: "/").last ?? []
        guard let dot = last.lastIndex(of: ".") else { return false }
        return dot > last.startIndex && dot < last.index(before: last.endIndex)
    }

    /// The whole of a piece of code is a file's name — "Page.swift", "Sources/Page.swift:120:7".
    private static func fileReference(_ c: [Character]) -> Bool {
        guard !c.isEmpty, c.count < 300, !c.contains(where: \.isWhitespace) else { return false }
        var name = c[...]
        // ":line" and ":line:column" at the end are not of the name.
        for _ in 0..<2 {
            guard let colon = name.lastIndex(of: ":"), colon < name.index(before: name.endIndex),
                  name[name.index(after: colon)...].allSatisfy({ $0.isASCII && $0.isNumber }) else { break }
            name = name[..<colon]
        }
        return extended(Array(name)) && name.allSatisfy { $0.isLetter || $0.isNumber || "_./~+-@".contains($0) }
    }

    /// An HTML tag — "<a href="x">", "</a>", "<br/>" — or comment from the "<" at `at`, cut into the parts the
    /// editor colours: the name with its brackets, each attribute's name, each value. nil — not one.
    private static func tag(_ c: [Character], _ at: Int) -> (pieces: [(String, MarkdownTag)], end: Int)? {
        var j = at + 1
        guard j < c.count else { return nil }
        if c[j] == "!" {
            guard j + 2 < c.count, c[j + 1] == "-", c[j + 2] == "-" else { return nil }
            var k = j + 3
            while k + 2 < c.count, !(c[k] == "-" && c[k + 1] == "-" && c[k + 2] == ">") { k += 1 }
            guard k + 2 < c.count else { return nil }
            return ([(String(c[at..<(k + 3)]), .comment)], k + 3)
        }
        let closing = c[j] == "/"
        if closing { j += 1 }
        guard j < c.count, c[j].isASCII, c[j].isLetter else { return nil }
        var k = j
        while k < c.count, c[k].isASCII, c[k].isLetter || c[k].isNumber || c[k] == "-" { k += 1 }
        var pieces: [(String, MarkdownTag)] = [(String(c[at..<k]), .name)]
        func space(_ ch: Character) -> Bool { ch == " " || ch == "\t" || ch == "\n" }
        while true {
            var s = k
            while s < c.count, space(c[s]) { s += 1 }
            guard s < c.count else { return nil }
            if c[s] == ">" { pieces.append((String(c[k...s]), .name)); return (pieces, s + 1) }
            if !closing, c[s] == "/", s + 1 < c.count, c[s + 1] == ">" { pieces.append((String(c[k...(s + 1)]), .name)); return (pieces, s + 2) }
            guard !closing, s > k, c[s].isLetter || c[s] == "_" || c[s] == ":" else { return nil }   // an attribute, after a space
            var e = s
            while e < c.count, c[e].isLetter || c[e].isNumber || "_.:-".contains(c[e]) { e += 1 }
            var v = e
            while v < c.count, space(c[v]) { v += 1 }
            guard v < c.count, c[v] == "=" else { pieces.append((String(c[k..<e]), .attribute)); k = e; continue }
            v += 1
            while v < c.count, space(c[v]) { v += 1 }
            guard v < c.count else { return nil }
            var w = v
            if c[v] == "\"" || c[v] == "'" {
                w = v + 1
                while w < c.count, c[w] != c[v] { w += 1 }
                guard w < c.count else { return nil }
                w += 1
            } else {
                while w < c.count, !space(c[w]), !"\"'=<>`".contains(c[w]) { w += 1 }
                guard w > v else { return nil }
            }
            pieces.append((String(c[k..<v]), .attribute))
            pieces.append((String(c[v..<w]), .value))
            k = w
        }
    }

    /// "[label](destination "title")" from the "[" at `at`: the label (brackets in it balanced), where it leads, and
    /// the place after the ")". nil — not a link written out in full.
    private static func bracket(_ c: [Character], _ at: Int) -> (label: String, destination: String, end: Int)? {
        var depth = 0, j = at
        while j < c.count {
            if c[j] == "\\" { j += 2; continue }
            if c[j] == "[" { depth += 1 } else if c[j] == "]" { depth -= 1; if depth == 0 { break } }
            j += 1
        }
        guard j < c.count, j + 1 < c.count, c[j + 1] == "(" else { return nil }
        var k = j + 2, round = 1
        while k < c.count {
            if c[k] == "(" { round += 1 } else if c[k] == ")" { round -= 1; if round == 0 { break } }
            k += 1
        }
        guard k < c.count else { return nil }
        var destination = String(c[(j + 2)..<k]).trimmingCharacters(in: .whitespaces)
        if let space = destination.firstIndex(where: { $0 == " " || $0 == "\t" }), !destination.hasPrefix("<") { destination = String(destination[..<space]) }   // (a title after it)
        if destination.hasPrefix("<"), let close = destination.firstIndex(of: ">") { destination = String(destination[destination.index(after: destination.startIndex)..<close]) }
        return (String(c[(at + 1)..<j]), destination, k + 1)
    }
}
