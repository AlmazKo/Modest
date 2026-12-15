import Foundation

/// GitHub-flavoured Markdown tables: finding them and rewriting them with aligned columns.
enum MarkdownTable {
    private enum Align { case none, left, right, center }

    /// The cells of a table row, trimmed; nil when the line has no cell separator. A pipe that is
    /// escaped or sits inside a code span does not separate cells.
    static func cells(_ l: [UInt16]) -> [[UInt16]]? {
        var cells = [[UInt16]](), cur = [UInt16]()
        var inCode = false, found = false, i = 0
        while i < l.count {
            let c = l[i]
            if c == 92, i + 1 < l.count { cur += [c, l[i + 1]]; i += 2; continue }
            if c == 96 { inCode.toggle() }
            if c == 124 && !inCode { cells.append(cur); cur = []; found = true } else { cur.append(c) }
            i += 1
        }
        guard found else { return nil }
        cells.append(cur)
        var trimmed = cells.map(trim)
        if trimmed.first?.isEmpty == true { trimmed.removeFirst() }   // the row began with a pipe
        if trimmed.last?.isEmpty == true { trimmed.removeLast() }     // and ended with one
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func trim(_ c: [UInt16]) -> [UInt16] {
        var a = 0, b = c.count
        while a < b && (c[a] == 32 || c[a] == 9) { a += 1 }
        while b > a && (c[b - 1] == 32 || c[b - 1] == 9) { b -= 1 }
        return Array(c[a..<b])
    }

    /// ":---", "---:", ":---:" or "---": the row under the header that makes it a table.
    private static func alignment(_ cell: [UInt16]) -> Align? {
        guard !cell.isEmpty else { return nil }
        let left = cell.first == 58, right = cell.last == 58
        let dashes = cell.dropFirst(left ? 1 : 0).dropLast(right && cell.count > 1 ? 1 : 0)
        guard !dashes.isEmpty, dashes.allSatisfy({ $0 == 45 }) else { return nil }
        return left && right ? .center : right ? .right : left ? .left : Align.none
    }

    static func isDelimiterRow(_ l: [UInt16]) -> Bool {
        cells(l)?.allSatisfy { alignment($0) != nil } ?? false
    }

    /// A row as it sits in the source: where the separating pipes are and the trimmed range of each cell.
    private struct Row {
        var leading: Int?                                  // index of the pipe that opens the row, if any
        var cells: [(range: Range<Int>, pipe: Int?)]       // trimmed content, and the pipe that closes it
    }

    private static func scan(_ l: [UInt16]) -> Row? {
        var pipes = [Int]()
        var inCode = false, i = 0
        while i < l.count {
            if l[i] == 92 { i += 2; continue }
            if l[i] == 96 { inCode.toggle() }
            if l[i] == 124 && !inCode { pipes.append(i) }
            i += 1
        }
        guard !pipes.isEmpty else { return nil }
        func trimmed(_ a: Int, _ b: Int) -> Range<Int> {
            var a = a, b = b
            while a < b && (l[a] == 32 || l[a] == 9) { a += 1 }
            while b > a && (l[b - 1] == 32 || l[b - 1] == 9) { b -= 1 }
            return a..<b
        }
        var cells = [(range: Range<Int>, pipe: Int?)]()
        var start = 0, leading: Int?
        for (n, p) in pipes.enumerated() {
            let r = trimmed(start, p)
            if n == 0 && r.isEmpty { leading = p } else { cells.append((r, p)) }
            start = p + 1
        }
        let last = trimmed(start, l.count)
        if !last.isEmpty { cells.append((last, nil)) }
        if cells.isEmpty { return nil }
        return Row(leading: leading, cells: cells)
    }

    /// For each line of the table that `line` belongs to: the visual column of every source index (and of
    /// the line end), such that the columns line up exactly as `format` would write them. The text itself
    /// is not touched. Empty when `line` is not in a table.
    /// `width` is the table's width in columns, for the rule drawn in place of the ---|--- row (the second one).
    /// `hidden` says which characters of a line are not shown (its markup, when Markdown is shown without it):
    /// they take no room, and a column is as wide as what is seen in it.
    static func columnMaps(around line: Int, in lines: TextLines, hidden: (Int) -> [Bool]? = { _ in nil }) -> (first: Int, maps: [[Int32]], width: Int) {
        guard scan(lines[line]) != nil else { return (line, [], 0) }
        var top = line, bottom = line
        while top > 0, line - top < 20_000, scan(lines[top - 1]) != nil { top -= 1 }
        while bottom + 1 < lines.count, bottom - line < 20_000, scan(lines[bottom + 1]) != nil { bottom += 1 }
        // The table starts at the row right above the first ---|--- row of this run of pipe lines.
        var found: Int?
        var probe = top + 1
        while probe <= bottom && found == nil {
            if isDelimiterRow(lines[probe]) && !isDelimiterRow(lines[probe - 1]) { found = probe }
            probe += 1
        }
        guard let d = found, line >= d - 1, let delimiter = cells(lines[d]) else { return (line, [], 0) }
        let first = d - 1
        let rows = (first...bottom).map { scan(lines[$0])! }
        let columns = rows.map(\.cells.count).max() ?? 0
        let aligns = (0..<columns).map { $0 < delimiter.count ? alignment(delimiter[$0]) ?? .none : Align.none }
        let masks = (first...bottom).map(hidden)
        func seen(_ offset: Int, _ range: Range<Int>) -> Int {
            let text = lines[first + offset]
            guard let mask = masks[offset] else { return displayWidth(text[range]) }
            return range.reduce(0) { $0 + (mask[$1] ? 0 : isWideUnit(text[$1]) ? 2 : 1) }
        }
        let widths = (0..<columns).map { col in max(3, rows.enumerated().map { offset, row in
            col < row.cells.count ? seen(offset, row.cells[col].range) : 0 }.max() ?? 0) }
        var starts = [Int](), x = 2   // "| " before the first cell, " | " between cells
        for w in widths { starts.append(x); x += w + 3 }

        var maps = [[Int32]]()
        for (offset, row) in rows.enumerated() {
            let n = lines[first + offset].count
            var m = [Int32](repeating: -1, count: n + 1)
            if let p = row.leading { m[p] = 0 }
            for (col, cell) in row.cells.enumerated() {
                let text = lines[first + offset]
                let space = widths[col] - seen(offset, cell.range)
                let pad = aligns[col] == .right ? space : aligns[col] == .center ? space / 2 : 0
                var x = starts[col] + pad   // a wide character takes two columns, and the next one starts after both
                for i in cell.range { m[i] = Int32(x); x += masks[offset]?[i] == true ? 0 : isWideUnit(text[i]) ? 2 : 1 }
                if let p = cell.pipe { m[p] = Int32(starts[col] + widths[col] + 1) }
            }
            // Whitespace takes what room there is between its neighbours; extra spaces share a column.
            var next = Int32.max
            var limit = [Int32](repeating: .max, count: n + 1)
            for i in stride(from: n, through: 0, by: -1) { if m[i] >= 0 { next = m[i] }; limit[i] = next }
            var prev: Int32 = -1
            for i in 0...n {
                if m[i] < 0 { m[i] = min(prev + 1, limit[i]) }
                prev = m[i]
            }
            maps.append(m)
        }
        return (first, maps, x - 1)
    }

    private static func isFence(_ l: [UInt16]) -> Bool {
        var i = 0
        while i < l.count && l[i] == 32 { i += 1 }
        return i + 2 < l.count && (l[i] == 96 || l[i] == 126) && l[i + 1] == l[i] && l[i + 2] == l[i]
    }

    /// Every table in the text with its lines rewritten: one space of padding, pipes in a column.
    /// The line count of a table never changes.
    static func format(_ lines: TextLines) -> [(range: ClosedRange<Int>, lines: [[UInt16]])] {
        var out = [(range: ClosedRange<Int>, lines: [[UInt16]])]()
        var inFence = false, i = 0
        while i < lines.count {
            if isFence(lines[i]) { inFence.toggle(); i += 1; continue }
            guard !inFence, i + 1 < lines.count, let header = cells(lines[i]), !isDelimiterRow(lines[i]),
                  let delimiter = cells(lines[i + 1]), delimiter.allSatisfy({ alignment($0) != nil }) else { i += 1; continue }
            var rows = [header], end = i + 1
            while end + 1 < lines.count, !isFence(lines[end + 1]), let row = cells(lines[end + 1]) { rows.append(row); end += 1 }

            let columns = max(delimiter.count, rows.map(\.count).max() ?? 0)
            let aligns = (0..<columns).map { $0 < delimiter.count ? alignment(delimiter[$0]) ?? .none : Align.none }
            let widths = (0..<columns).map { col in max(3, rows.map { col < $0.count ? displayWidth($0[col]) : 0 }.max() ?? 0) }
            var indent = 0
            while indent < lines[i].count && lines[i][indent] == 32 { indent += 1 }
            let lead = [UInt16](repeating: 32, count: indent)

            func line(_ cell: (Int) -> [UInt16]) -> [UInt16] {
                var l = lead + [124]
                for col in 0..<columns { l += [32] + cell(col) + [32, 124] }
                return l
            }
            func padded(_ c: [UInt16], _ col: Int) -> [UInt16] {
                let space = widths[col] - displayWidth(c)
                let before = aligns[col] == .right ? space : aligns[col] == .center ? space / 2 : 0
                return [UInt16](repeating: 32, count: before) + c + [UInt16](repeating: 32, count: space - before)
            }
            var table = [line { padded($0 < header.count ? header[$0] : [], $0) }]
            table.append(line { col in
                let w = widths[col]
                switch aligns[col] {
                case .none: return [UInt16](repeating: 45, count: w)
                case .left: return [58] + [UInt16](repeating: 45, count: w - 1)
                case .right: return [UInt16](repeating: 45, count: w - 1) + [58]
                case .center: return [58] + [UInt16](repeating: 45, count: w - 2) + [58]
                }
            })
            for row in rows.dropFirst() { table.append(line { padded($0 < row.count ? row[$0] : [], $0) }) }
            out.append((i...end, table))
            i = end + 1
        }
        return out
    }
}

/// Column maps for the Markdown tables of one buffer, computed when a line is first asked for and dropped
/// on every edit.
final class TableLayout {
    private var maps = [Int: [Int32]]()
    private var plain = Set<Int>()
    private var rules = [Int: Int]()   // the ---|--- line of each table -> the table's width in columns

    /// Set for a table's ---|--- row once its map has been asked for: how wide a rule to draw there.
    func ruleWidth(_ line: Int) -> Int? { rules[line] }

    func invalidate() {
        rules.removeAll(keepingCapacity: true)
        maps.removeAll(keepingCapacity: true)
        plain.removeAll(keepingCapacity: true)
    }

    func map(for line: Int, in lines: TextLines, isCode: (Int) -> Bool, hidden: (Int) -> [Bool]? = { _ in nil }) -> [Int32]? {
        if let m = maps[line] { return m }
        if plain.contains(line) || !lines[line].contains(124) { return nil }
        let table = isCode(line) ? (first: line, maps: [], width: 0) : MarkdownTable.columnMaps(around: line, in: lines, hidden: hidden)
        if table.maps.isEmpty { plain.insert(line); return nil }
        rules[table.first + 1] = table.width
        for (offset, m) in table.maps.enumerated() { maps[table.first + offset] = m }
        return maps[line]
    }
}

/// Links in Markdown: `[text](to)`, `![image](to)`, `[text][label]` and `[label]` with a `[label]: to` line
/// somewhere, `<https://…>` and a bare `https://…`.
enum MarkdownLink {
    private static func text(_ l: [UInt16], _ r: Range<Int>) -> String { String(decoding: l[r], as: UTF16.self) }

    /// Whether column i is inside a code span: an odd number of backticks stand before it.
    private static func inCode(_ l: [UInt16], _ i: Int) -> Bool {
        var n = 0, k = 0
        while k < i { if l[k] == 92 { k += 2; continue }; if l[k] == 96 { n += 1 }; k += 1 }
        return n % 2 == 1
    }

    /// The closing bracket for the opening one at i (nested ones skipped), on the same line.
    private static func close(_ l: [UInt16], _ i: Int, _ open: UInt16, _ shut: UInt16) -> Int? {
        var depth = 0, k = i
        while k < l.count {
            if l[k] == 92 { k += 2; continue }
            if l[k] == open { depth += 1 } else if l[k] == shut { depth -= 1; if depth == 0 { return k } }
            k += 1
        }
        return nil
    }

    /// What is between the parentheses, without a title: `<a path>` or the text up to the first space.
    private static func destination(_ l: [UInt16], _ r: Range<Int>) -> String {
        var a = r.lowerBound, b = r.upperBound
        while a < b && (l[a] == 32 || l[a] == 9) { a += 1 }
        if a < b, l[a] == 60, let end = l[a..<b].firstIndex(of: 62) { return text(l, (a + 1)..<end) }
        if let space = l[a..<b].firstIndex(where: { $0 == 32 || $0 == 9 }) { b = space }
        return text(l, a..<b)
    }

    /// A `[label]: to` line: the label, lower-cased, and where `to` stands.
    private static func definition(_ l: [UInt16]) -> (label: String, to: Range<Int>)? {
        var i = 0
        while i < l.count && i < 4 && l[i] == 32 { i += 1 }
        guard i < l.count, l[i] == 91, let j = close(l, i, 91, 93), j + 1 < l.count, l[j + 1] == 58 else { return nil }
        var a = j + 2
        while a < l.count && (l[a] == 32 || l[a] == 9) { a += 1 }
        var b = a
        if a < l.count, l[a] == 60, let end = l[a...].firstIndex(of: 62) { a += 1; b = end } else { while b < l.count && l[b] != 32 && l[b] != 9 { b += 1 } }
        return a < b ? (text(l, (i + 1)..<j).lowercased(), a..<b) : nil
    }

    private static func defined(_ label: String, in lines: TextLines) -> String? {
        let wanted = label.lowercased()
        for l in lines where l.contains(58) {
            if let d = definition(l), d.label == wanted { return text(l, d.to) }
        }
        return nil
    }

    /// The link the position is on: the columns it takes and where it says it leads.
    static func find(in lines: TextLines, at p: Pos) -> (cols: Range<Int>, to: String)? {
        guard p.line < lines.count else { return nil }
        let l = lines[p.line]
        if let d = definition(l) { return d.to.contains(p.col) ? (d.to, text(l, d.to)) : nil }
        var i = 0
        while i < l.count {
            if l[i] == 92 { i += 2; continue }
            guard l[i] == 91, !inCode(l, i), let j = close(l, i, 91, 93) else { i += 1; continue }
            let start = i > 0 && l[i - 1] == 33 ? i - 1 : i
            if j + 1 < l.count, l[j + 1] == 40, let k = close(l, j + 1, 40, 41) {
                if (start...k).contains(p.col) { return (start..<(k + 1), destination(l, (j + 2)..<k)) }
                i = k + 1
            } else if j + 1 < l.count, l[j + 1] == 91, let k = close(l, j + 1, 91, 93) {
                if (start...k).contains(p.col) {
                    let label = k > j + 2 ? text(l, (j + 2)..<k) : text(l, (i + 1)..<j)
                    return defined(label, in: lines).map { (start..<(k + 1), $0) }
                }
                i = k + 1
            } else {
                if (start...j).contains(p.col), let to = defined(text(l, (i + 1)..<j), in: lines) { return (start..<(j + 1), to) }
                i += 1   // (a bracket may hold a link of its own)
            }
        }
        // <https://…> and a bare https://…
        let http = Array("http".utf16)
        var from = 0
        while from + 7 < l.count {
            guard let at = (from..<(l.count - 6)).first(where: { l[$0] == 104 && l[$0..<($0 + 4)].elementsEqual(http) }) else { break }
            var a = at + 4
            if a < l.count, l[a] == 115 { a += 1 }
            guard a + 2 < l.count, l[a] == 58, l[a + 1] == 47, l[a + 2] == 47, at == 0 || !isWordUnit(l[at - 1]), !inCode(l, at) else { from = at + 4; continue }
            var b = a + 3
            while b < l.count, l[b] > 32, l[b] != 60, l[b] != 62, l[b] != 34, l[b] != 96 { b += 1 }
            // The sentence's own punctuation is not the address's; nor is a bracket it did not open.
            while b > a + 3, let c = Optional(l[b - 1]), [46, 44, 59, 58, 33, 63, 39, 42, 95].contains(c)
                    || (c == 41 && l[at..<b].filter { $0 == 40 }.count < l[at..<b].filter { $0 == 41 }.count) || c == 93 { b -= 1 }
            if (at..<b).contains(p.col) { return (at..<b, text(l, at..<b)) }
            from = b
        }
        return nil
    }

    /// A heading's anchor as GitHub makes it: lower case, punctuation dropped, spaces to hyphens.
    static func anchor(of heading: [UInt16]) -> String {
        let title = String(decoding: heading.drop { $0 == 35 }, as: UTF16.self).trimmingCharacters(in: .whitespaces)
        return String(title.lowercased().compactMap { c -> Character? in
            c == " " ? "-" : c.isLetter || c.isNumber || c == "-" || c == "_" ? c : nil
        })
    }
}

/// Markdown shown without its markup: which characters of a line are left out, and where the rest then stand.
enum MarkdownRender {
    struct Line {
        var map: [Int32]     // per character the column it is drawn at, and after the last the line's width
        var hidden: [Bool]
    }

    /// `kinds` are the line's, from the tokenizer. Left out: a heading's #s, the marks of emphasis, strike and
    /// inline code, a link's brackets and address (an image's ! too), a fence's backticks, the backslash of an
    /// escape. A quote's > and a list's bullet keep their place — they are drawn as a bar and a dot — and a
    /// checkbox stays as written. Nil when nothing is left out.
    static func line(_ l: [UInt16], kinds: [UInt8], fence: Bool) -> Line? {
        guard let hidden = hidden(l, kinds: kinds, fence: fence) else { return nil }
        let n = l.count
        var map = [Int32](repeating: 0, count: n + 1)
        var v = 0, i = 0
        while i < n {
            map[i] = Int32(v)
            let c = l[i]
            if hidden[i] { i += 1; continue }
            if c == 9 { v = (v / tabWidth + 1) * tabWidth; i += 1; continue }
            if c & 0xFC00 == 0xD800, i + 1 < n { map[i + 1] = Int32(v); v += 2; i += 2; continue }
            v += isWideUnit(c) ? 2 : 1
            i += 1
        }
        map[n] = Int32(v)
        return Line(map: map, hidden: hidden)
    }

    /// Which characters of the line are left out; nil when none is.
    static func hidden(_ l: [UInt16], kinds: [UInt8], fence: Bool) -> [Bool]? {
        let n = l.count
        var hidden = [Bool](repeating: false, count: n)
        var first = 0
        while first < n && l[first] == 32 { first += 1 }
        guard first < n else { return nil }
        let marker = Kind.marker.rawValue, string = Kind.string.rawValue, comment = Kind.comment.rawValue
        var any = false
        if fence {
            var j = first
            while j < n && l[j] == l[first] { hidden[j] = true; j += 1 }
            any = j > first
        } else {
            var i = 0
            while i < n {
                let c = l[i], k = kinds[i]
                var hide = false
                if k == marker {
                    if c == 91, i + 2 < n, l[i + 2] == 93, kinds[i + 1] == marker { i += 3; continue }   // [ ]
                    hide = c != 124 && !(c == 62 && i == first)
                } else if k == string {
                    hide = c == 96
                } else if k == comment {
                    hide = true
                } else if k == 0, c == 33, i + 1 < n, l[i + 1] == 91, kinds[i + 1] == marker {
                    hide = true   // the ! of an image
                } else if c == 92, i + 1 < n, l[i + 1] < 128, !isWordUnit(l[i + 1]), l[i + 1] > 32, k != Kind.code.rawValue {
                    hidden[i] = true; any = true
                    i += 2   // the character it escapes is shown, whatever it is
                    continue
                }
                if hide { hidden[i] = true; any = true }
                i += 1
            }
            if l[first] == 35, hidden[first] {   // the space after a heading's #s goes with them
                var j = first
                while j < n && l[j] == 35 { j += 1 }
                if j < n, l[j] == 32 { hidden[j] = true }
            }
        }
        return any ? hidden : nil
    }

    /// A line of nothing but ---, *** or ___: drawn as a rule.
    static func isRule(_ l: [UInt16]) -> Bool {
        var mark: UInt16 = 0, count = 0
        for c in l where c != 32 {
            guard c == 45 || c == 42 || c == 95, mark == 0 || mark == c else { return false }
            mark = c; count += 1
        }
        return count >= 3
    }
}
