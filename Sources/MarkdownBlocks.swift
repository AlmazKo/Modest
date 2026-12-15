import Foundation

/// A piece of a line of Markdown, as it reads: its text without the markup, and what the markup said of it.
struct MarkdownInline: Equatable {
    var text: String
    var bold = false, italic = false, code = false, strike = false
    /// Where a link leads; for an image in the middle of a line, the picture's place (its alt text stands for it).
    var link: String?
    var image = false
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

    var line: Int {
        switch self {
        case .heading(_, _, let l), .paragraph(_, let l), .code(_, _, let l), .quote(_, let l), .list(_, _, _, let l), .rule(let l),
             .table(_, _, _, let l), .image(_, _, let l): return l
        }
    }
}

/// Markdown read into blocks, for the page a Markdown file is shown as. Not the tree the highlighter keeps: that one
/// answers "what colour is this character", this one "what is on the page" — a paragraph's lines joined, a list's
/// items nested, a table's cells apart. CommonMark's everyday part and GitHub's tables, tasks and strikethrough;
/// what it does not know (reference links, HTML) is left as the text it is.
enum MarkdownParser {
    private typealias Line = (text: String, number: Int)

    static func parse(_ text: [String]) -> [MarkdownBlock] {
        var lines: [Line] = text.enumerated().map { (text: $0.element, number: $0.offset) }
        var front = [MarkdownBlock]()
        // What a file begins with between two "---": its front matter, shown as the YAML it is.
        if let first = lines.first, trimmed(first.text) == "---",
           let end = lines.dropFirst().firstIndex(where: { ["---", "..."].contains(trimmed($0.text)) }) {
            front = [.code(language: "yaml", lines: lines[1..<end].map(\.text), line: 0)]
            lines = Array(lines[(end + 1)...])
        }
        return front + blocks(lines)
    }

    // MARK: Blocks

    private static func blocks(_ lines: [Line]) -> [MarkdownBlock] {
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
                out.append(.heading(level: h.level, text: inline(h.text), line: number))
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
                out.append(.quote(blocks(body), line: number))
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
                    items.append(MarkdownItem(task: task, blocks: blocks(body)))
                    var j = i   // blank lines between two items do not end the list
                    while j < n, blank(lines[j].text) { j += 1 }
                    if j < n, let next = marker(lines[j].text), next.indent == first.indent, next.ordered == first.ordered { i = j }
                }
                out.append(.list(ordered: first.ordered, start: first.number, items: items, line: number))
                continue
            }
            if s.contains("|"), i + 1 < n, let alignment = delimiter(lines[i + 1].text), cells(s).count == alignment.count {
                let header = cells(s).map(inline)
                var rows = [[[MarkdownInline]]]()
                i += 2
                while i < n, !blank(lines[i].text), lines[i].text.contains("|") {
                    var row = cells(lines[i].text).map(inline)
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
            if level > 0 { out.append(.heading(level: level, text: inline(text), line: number)) }
            else if let picture = picture(text) { out.append(.image(alt: picture.alt, path: picture.path, line: number)) }
            else { out.append(.paragraph(inline(text), line: number)) }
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

    /// A paragraph that is one picture and nothing else — alone, or as a link's whole text.
    private static func picture(_ text: String) -> (alt: String, path: String)? {
        let c = Array(text)
        var from = 0
        if c.first == "[", c.count > 1, c[1] == "!" { from = 1 }
        guard from < c.count, c[from] == "!", from + 1 < c.count, c[from + 1] == "[",
              let found = bracket(c, from + 1), !found.destination.isEmpty else { return nil }
        if from == 0 { return found.end == c.count ? (found.label, found.destination) : nil }
        guard found.end < c.count, c[found.end] == "]", c.last == ")" else { return nil }
        return (found.label, found.destination)
    }

    // MARK: Inlines

    static func inline(_ text: String) -> [MarkdownInline] {
        var out = [MarkdownInline]()
        scan(Array(text), MarkdownInline(text: ""), &out)
        var merged = [MarkdownInline]()
        for piece in out where !piece.text.isEmpty {
            var plain = piece
            plain.text = ""
            if var last = merged.last, MarkdownInline(text: "", bold: last.bold, italic: last.italic, code: last.code, strike: last.strike, link: last.link, image: last.image) == plain {
                last.text += piece.text
                merged[merged.count - 1] = last
            } else { merged.append(piece) }
        }
        return merged
    }

    private static let entities: [String: String] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}", "copy": "©", "mdash": "—", "ndash": "–", "hellip": "…", "#39": "'"]

    private static func scan(_ c: [Character], _ base: MarkdownInline, _ out: inout [MarkdownInline]) {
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
                out.append(piece)
                i = close + n
                continue
            }
            if ch == "!", i + 1 < c.count, c[i + 1] == "[", let found = bracket(c, i + 1) {
                flush(&out)
                var piece = base
                piece.text = found.label.isEmpty ? found.destination : found.label
                piece.image = true
                piece.link = found.destination
                out.append(piece)
                i = found.end
                continue
            }
            if ch == "[", let found = bracket(c, i) {
                flush(&out)
                var inner = base
                inner.link = found.destination
                scan(Array(found.label), inner, &out)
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
                        scan(Array(c[(i + length + (n - length))..<close]), inner, &out)
                        i = close + length
                        done = true
                    }
                }
                if !done { plain += String(repeating: String(ch), count: n); i += n }
                continue
            }
            if ch == "&", let j = c[i...].prefix(10).firstIndex(of: ";"), let entity = entities[String(c[(i + 1)..<j])] {
                plain += entity
                i = j + 1
                continue
            }
            plain.append(ch)
            i += 1
        }
        flush(&out)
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
