import AppKit

/// CSV and TSV: what separates the cells, and a cell as written against a cell as read.
struct Delimited: Equatable, Sendable {
    let separator: UInt16
    let quote: UInt16?   // nil means literal quotes
    init(_ separator: UInt16, quote: UInt16? = 34) {
        self.separator = separator
        self.quote = quote
    }

    /// A quote at the start of a field opens it. A doubled quote inside leaves it open.
    private struct Scanner {
        var quoted = false, start = true

        mutating func take(_ c: UInt16, quote: UInt16?, delimiter: Bool) -> Bool {
            if c == quote && (quoted || start) {
                quoted.toggle()
                start = !quoted
                return false
            }
            start = !quoted && delimiter
            return start
        }
    }

    /// Prefer a separator present in several records over punctuation repeated in one field.
    static func separator(for url: URL?, lines: TextLines, quote: UInt16? = 34) -> UInt16? {
        switch url?.pathExtension.lowercased() {
        case "tsv", "tab": return 9
        case "csv":
            let candidates: [UInt16] = [44, 59, 9, 124]
            var counts = Array(repeating: 0, count: candidates.count)
            var votes = counts, totals = counts, scanner = Scanner(), rows = 0
            for line in lines.prefix(32) {
                for c in line {
                    let k = candidates.firstIndex(of: c)
                    if scanner.take(c, quote: quote, delimiter: k != nil), let k { counts[k] += 1 }
                }
                if scanner.quoted { continue }
                scanner = Scanner()
                for k in counts.indices where counts[k] > 0 {
                    votes[k] += 1
                    totals[k] += counts[k]
                    counts[k] = 0
                }
                rows += 1
                if rows == 8 { break }
            }
            let best = votes.indices.max { (votes[$0], totals[$0]) < (votes[$1], totals[$1]) }!
            return candidates[best]
        default: return nil
        }
    }

    /// An open quote carries its column to the next physical line. Indexed UTF-8 needs
    /// only the ASCII delimiters, so finding the record boundaries doesn't decode the file.
    private func scan(_ lines: TextLines, _ i: Int, from carry: Int?) -> (fields: Int, next: Int?) {
        var scanner = Scanner(quoted: carry != nil), column = carry ?? 0
        if lines.withBytes(i, { bytes -> Void in
            for c in bytes where scanner.take(UInt16(c), quote: quote, delimiter: UInt16(c) == separator) { column += 1 }
        }) == nil {
            for c in lines[i] where scanner.take(c, quote: quote, delimiter: c == separator) { column += 1 }
        }
        return (column + 1, scanner.quoted ? column : nil)
    }

    /// Only lines inside a quoted field need a remembered column. A jump far into
    /// a file can use provisional colours while the skipped lines are scanned.
    @MainActor final class Colors {
        private static let palette = [Kind.number, .string, .key, .meta, .yamlKey, .plain].map(\.rawValue)
        private let format: Delimited
        private var through = 0, carried = [Int: Int]()
        private var pending: Task<Void, Never>?

        init(_ format: Delimited) { self.format = format }

        func invalidate(from line: Int) {
            pending?.cancel()
            pending = nil
            through = min(through, line)
        }

        func color(_ line: Int, _ lines: TextLines, _ text: [UInt16], _ kinds: inout [UInt8], refresh: @escaping @MainActor () -> Void) {
            if format.quote != nil && line - through > 1024 {
                if pending == nil {
                    let start = through, initial = carried[start], format = self.format
                    pending = Task.detached(priority: .userInitiated) { [weak self] in
                        var carry = initial, found = [Int: Int]()
                        for i in start..<lines.count {
                            if Task.isCancelled { return }
                            carry = format.scan(lines, i, from: carry).next
                            if let carry { found[i + 1] = carry }
                        }
                        await MainActor.run { [weak self, found] in
                            guard let self, !Task.isCancelled else { return }
                            self.carried = self.carried.filter { $0.key <= start }
                            self.carried.merge(found) { _, new in new }
                            self.through = lines.count
                            self.pending = nil
                            refresh()
                        }
                    }
                }
            } else if format.quote != nil {
                while through < line {
                    carried[through + 1] = format.scan(lines, through, from: carried[through]).next
                    through += 1
                }
            }
            var column = line <= through ? carried[line] ?? 0 : 0
            var scanner = Scanner(quoted: line <= through && carried[line] != nil)
            if kinds.count < text.count { kinds = Array(repeating: 0, count: text.count) }
            for (i, c) in text.enumerated() {
                if scanner.take(c, quote: format.quote, delimiter: c == format.separator) {
                    kinds[i] = Kind.comment.rawValue
                    column += 1
                } else { kinds[i] = Self.palette[column % Self.palette.count] }
            }
        }
    }

    /// A record's first file line is its number until the first embedded newline.
    /// Keep no extra array at all for the common one-line case.
    struct Records {
        private var starts = [Int]()
        private(set) var count = 0, columns = 1
        let format: Delimited
        private(set) var complete = true

        init(_ lines: TextLines, _ format: Delimited) {
            self.format = format
            let n = lines.count
            let end = n > 1 && lines.length(n - 1) == 0 ? n - 1 : n
            var carry: Int?, first = 0
            for i in 0..<end {
                let scan = format.scan(lines, i, from: carry)
                carry = scan.next
                if carry != nil && i + 1 < end { continue }
                complete = carry == nil
                if i != first && starts.isEmpty { starts = Array(0...first) }
                if !starts.isEmpty { starts.append(i + 1) }
                count += 1
                columns = max(columns, scan.fields)
                first = i + 1
            }
        }

        func line(_ record: Int) -> Int { starts.isEmpty ? record : starts[record] }

        func containing(_ line: Int) -> Int? {
            guard line >= 0, line < self.line(count) else { return nil }
            if starts.isEmpty { return line }
            var lo = 0, hi = count
            while lo + 1 < hi {
                let mid = (lo + hi) / 2
                if starts[mid] <= line { lo = mid } else { hi = mid }
            }
            return lo
        }

        mutating func shift(after record: Int, by delta: Int) {
            guard delta != 0 else { return }
            if starts.isEmpty { starts = Array(0...count) }
            for i in (record + 1)...count { starts[i] += delta }
        }
    }

    func split(_ l: [UInt16]) -> [Range<Int>] {
        var out = [Range<Int>](), from = 0, scanner = Scanner()
        for (i, c) in l.enumerated() where scanner.take(c, quote: quote, delimiter: c == separator) {
            out.append(from..<i)
            from = i + 1
        }
        out.append(from..<l.count)
        return out
    }

    func quoted(_ cell: ArraySlice<UInt16>) -> Bool {
        quote != nil && cell.count >= 2 && cell.first == quote && cell.last == quote
    }

    /// A cell as it reads: without the surrounding quotes, doubled quotes taken as one.
    func read(_ cell: ArraySlice<UInt16>) -> String {
        guard quoted(cell), let quote else { return String(decoding: cell, as: UTF16.self) }
        let mark = String(decoding: [quote], as: UTF16.self)
        return String(decoding: cell.dropFirst().dropLast(), as: UTF16.self).replacingOccurrences(of: mark + mark, with: mark)
    }

    /// Where in the cell as it reads a place of the cell as it is written falls: the quotes round it and the doubled ones do not count.
    func shown(_ cell: ArraySlice<UInt16>, _ offset: Int) -> Int {
        guard quoted(cell) else { return min(max(offset, 0), cell.count) }
        var n = 0, i = cell.startIndex + 1
        let stop = min(cell.startIndex + offset, cell.endIndex - 1)
        while i < stop {
            i += cell[i] == quote && i + 1 < cell.endIndex - 1 && cell[i + 1] == quote ? 2 : 1
            n += 1
        }
        return n
    }

    /// A value as it is written in a cell: in quotes when it holds the separator, a quote, or space at its ends.
    func written(_ value: String) -> String? {
        let value = value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let needsQuote = value.contains("\n") || value.utf16.contains(separator)
        guard let quote else { return needsQuote ? nil : value }
        guard needsQuote || value.utf16.contains(quote) || value != value.trimmingCharacters(in: .whitespaces) else { return value }
        let mark = String(decoding: [quote], as: UTF16.self)
        return mark + value.replacingOccurrences(of: mark, with: mark + mark) + mark
    }

    static let clipboard = Delimited(9)
}

/// A CSV or TSV file as a table, in place of its text — a grid of our own, as IDEA's data editor is: the editor's
/// font, a cell cursor moved by the arrows, a range chosen with Shift or the mouse, a cell edited where it stands,
/// a click on a column's name to sort by it. It is drawn by the editor's Metal renderer (`SheetCanvas`): the same
/// atlas of glyphs, the same pass.
/// The text stays what the file is: a row is a record of the editor's buffer, read as it is shown, and a cell changed
/// is that range changed through the editor — its undo, its unsaved mark, its saving. The first line
/// names the columns. Sorting is of the view: it moves no line in the file.
@MainActor final class Sheet: NSObject, NSTextFieldDelegate {
    struct Cell: Equatable { var row: Int, column: Int }

    let editor: EditorView
    let format: Delimited
    private var separator: UInt16 { format.separator }
    let canvas = SheetCanvas()
    var view: NSView { canvas }

    private(set) var order = [Int]()                                  // a row of the table → its record in the file
    private(set) var sorted: (column: Int, ascending: Bool)?
    private(set) var titles = [String]()
    /// How many characters wide each column's text is, at the most, in the rows looked at: what its width is made from.
    private(set) var measure = [Int]()
    private var applying = false                                      // the change under way is this table's own
    private var lines: TextLines { editor.buffer.lines }

    /// The cell cursor and the cell the choice was begun at: one cell when they are the same.
    private(set) var head = Cell(row: 0, column: 0), anchor = Cell(row: 0, column: 0)
    private var field: NSTextField?
    private var editing: Cell?

    var columns: Int { titles.count }
    /// The first line names the columns — or is a row like the others, and the columns are C1, C2… as IDEA calls them.
    var hasHeader: Bool { editor.sheetHasHeader }
    private var firstRow: Int { hasHeader ? 1 : 0 }
    /// Columns put out of sight: of the view, as the sorting is; the file keeps them.
    private(set) var hidden = Set<Int>()
    private var records: Delimited.Records
    private var last: Int { records.count }
    var lineCount: Int { lines.count }
    private weak var source: TextBuffer?
    var showsCurrentBuffer: Bool { source === editor.buffer }

    /// Keep a permutation only for sorted data. Re-sorting on return can move the selection
    /// onto unrelated records if the user edited a sort key before switching tabs.
    struct Place {
        let format: Delimited, edits: Int
        let sorted: (column: Int, ascending: Bool)?
        let sortedOrder: [Int]?
        let hidden: Set<Int>
        let anchor, head: Cell
        let rowsChosen: Bool
        let scroll: (x: Int, y: Int), widths: [Int: Int], font: AtlasKey
    }

    func remember() {
        guard showsCurrentBuffer else { return }
        editor.sheetPlace = Place(format: format, edits: editor.buffer.edits, sorted: sorted,
                                  sortedOrder: sorted == nil ? nil : order, hidden: hidden,
                                  anchor: anchor, head: head, rowsChosen: rowsChosen, scroll: (canvas.scrollX, canvas.scrollY),
                                  widths: canvas.resized, font: canvas.atlas.key)
    }

    init(editor: EditorView, separator: UInt16, prepared: Delimited.Records? = nil) {
        self.editor = editor
        self.source = editor.buffer
        format = Delimited(separator, quote: editor.sheetQuote)
        records = prepared ?? Delimited.Records(editor.buffer.lines, format)
        super.init()
        canvas.sheet = self
        editor.focusProxy = canvas
        editor.onMatchesShown = { [weak self] in self?.canvas.redraw() }
        let saved = editor.sheetPlace
        editor.sheetPlace = nil
        if let place = saved, place.format == format, place.edits == editor.buffer.edits {
            order = place.sortedOrder ?? []
            sorted = place.sorted
            hidden = place.hidden
            anchor = place.anchor
            head = place.head
            rowsChosen = place.rowsChosen
            if place.font == canvas.atlas.key {
                canvas.resized = place.widths
                (canvas.scrollX, canvas.scrollY) = place.scroll
            }
        }
        columnsFromText()
        if sorted == nil || order.count != max(0, last - firstRow) { rebuild() }
    }

    func line(of record: Int) -> Int { records.line(record) }

    private func end(_ record: Int) -> Pos {
        let i = line(of: record + 1) - 1
        return Pos(i, lines.length(i))
    }

    private func raw(record: Int) -> [UInt16] {
        let first = line(of: record)
        if first + 1 == line(of: record + 1) { return lines[first] }
        return editor.buffer.text(Pos(first, 0), end(record))
    }

    /// Embedded newlines occupy one UTF-16 unit in the joined record, including in a CRLF file.
    private func position(_ offset: Int, in record: Int) -> Pos {
        var col = offset, line = line(of: record)
        while line + 1 < self.line(of: record + 1), col > lines.length(line) {
            col -= lines.length(line) + 1
            line += 1
        }
        return Pos(line, col)
    }

    func offset(of pos: Pos, in record: Int) -> Int {
        var offset = pos.col
        for line in line(of: record)..<pos.line { offset += lines.length(line) + 1 }
        return offset
    }

    // MARK: Columns and rows

    /// Count columns over the whole file. Only widths are sampled.
    private func columnsFromText() {
        Trace.mark("table columns")
        // The first rows, and as many again from all down the file: a long file's later rows are wider (its numbers grow).
        let head = min(last, 300), step = max(1, (last - head) / 300)
        let sample = Array(0..<head) + Array(stride(from: head, to: last, by: step))
        let count = records.columns
        measure = [Int](repeating: 3, count: count)
        titles = [String](repeating: "", count: count)
        for line in sample {
            let l = raw(record: line)
            for (k, r) in format.split(l).enumerated() where k < count {
                let text = format.read(l[r])
                if line == 0 && hasHeader { titles[k] = text }
                measure[k] = max(measure[k], displayWidth(text.utf16) + (line == 0 && hasHeader ? 2 : 0))   // (the header's arrow wants room too)
            }
        }
        if !hasHeader { titles = (1...count).map { "C\($0)" }; measure = zip(measure, titles).map { max($0, $1.count + 2) } }
        hidden = hidden.filter { $0 < count }
        if hidden.count >= count { hidden.removeAll() }
        if let sorted, sorted.column >= count { self.sorted = nil }
        canvas.columnsChanged()
    }

    func value(line: Int, column: Int) -> String {
        let l = raw(record: line), cells = format.split(l)
        return column < cells.count ? format.read(l[cells[column]]) : ""
    }

    func raw(row: Int) -> [UInt16] { raw(record: order[row]) }

    func values(row: Int) -> [String] {
        let l = raw(row: row)
        return format.split(l).map { format.read(l[$0]) }
    }

    /// The rows in the order asked for: by a column's values — as numbers when they all are — or as the file has them.
    private func rebuild(keepingSelection: Bool = false) {
        let oldOrder = keepingSelection ? order : []
        Trace.mark("table rebuild")
        order = last > firstRow ? Array(firstRow..<last) : []
        if let sorted {
            let keys = order.map { value(line: $0, column: sorted.column) }
            let numbers = keys.map { $0.isEmpty ? nil : Double($0.replacingOccurrences(of: ",", with: ".")) }
            let numeric = zip(keys, numbers).allSatisfy { $0.isEmpty || $1 != nil } && numbers.contains { $0 != nil }
            let places = Array(order.indices).sorted { a, b in
                let less: Bool, same: Bool
                if numeric {
                    let x = numbers[a] ?? -.infinity, y = numbers[b] ?? -.infinity
                    less = x < y; same = x == y
                } else {
                    let r = keys[a].localizedStandardCompare(keys[b])
                    less = r == .orderedAscending; same = r == .orderedSame
                }
                return same ? a < b : less == sorted.ascending
            }
            order = places.map { order[$0] }
        }
        if !oldOrder.isEmpty { followSelection(from: oldOrder) }
        head = clamp(head); anchor = clamp(anchor)
        Trace.mark("table \(order.count) rows" + (sorted.map { ", sorted by \($0.column)" } ?? ""))
        canvas.redraw()
        onCursor?()
    }

    /// Sorting must never select unrelated records. A rectangular selection that
    /// splits into several runs becomes just the active cell.
    private func followSelection(from old: [Int]) {
        let rows = chosen.rows
        if rows.count == order.count && rows.count > 1 { return }
        guard let active = order.firstIndex(of: old[head.row]) else { return }
        if rows.count == 1 { head.row = active; anchor.row = active; return }
        let selected = Set(old[rows])
        let first = order.firstIndex { selected.contains($0) }!
        if first + rows.count <= order.count, order[first...].prefix(rows.count).allSatisfy(selected.contains) {
            let last = first + rows.count - 1
            head.row = active == first ? first : last
            anchor.row = head.row == first ? last : first
        } else {
            head.row = active
            if rowsChosen { head = inSight(head, from: head.column) }
            anchor = head
            rowsChosen = false
        }
    }

    /// The cursor or the choice moved, or what is chosen changed: the status bar's position (`positionStatus`).
    var onCursor: (() -> Void)?

    /// The cursor as the status bar says it — its line in the file and its column — then what is chosen: how many
    /// cells, and when they are numbers, what they add up to. (Up to `summed` cells: this comes on every move.)
    var positionStatus: String {
        guard !applying, !order.isEmpty else { return "" }
        var s = "\(line(of: order[head.row]) + 1):\(head.column + 1)"
        guard anchor != head else { return s }
        let (rows, cols) = chosen
        s += String(localized: .statusSelection(String(localized: .statusCells(rows.count, cols.count))))
        guard rows.count * cols.count <= Self.summed else { return s }
        var sum = 0.0, count = 0
        for r in rows {
            let l = raw(row: r), cells = format.split(l)
            for c in cols where c < cells.count {
                let text = format.read(l[cells[c]])
                if text.isEmpty { continue }
                guard let n = Double(text.replacingOccurrences(of: ",", with: ".")) else { return s }
                sum += n; count += 1
            }
        }
        guard count > 1 else { return s }
        func shown(_ n: Double) -> String { n.formatted(.number.precision(.fractionLength(0...4)).grouping(.never).locale(Locale(identifier: "en_US_POSIX"))) }
        return s + "  " + String(localized: .statusSum(shown(sum), shown(sum / Double(count))))
    }
    private static let summed = 20_000

    /// The cursor on the row that is this line of the file, as Go to Line asks.
    func goTo(line: Int, column: Int) {
        guard let record = records.containing(line - 1), let row = order.firstIndex(of: record) else { NSSound.beep(); return }
        select(Cell(row: row, column: column - 1))
    }

    private func clamp(_ c: Cell) -> Cell { Cell(row: min(max(c.row, 0), max(0, order.count - 1)), column: min(max(c.column, 0), max(0, columns - 1))) }

    /// The text changed by other hands — typed in, undone, reloaded from disk.
    func changed() {
        guard !applying, field == nil else { return }   // (a cell being typed in is not to be reloaded from under the typing)
        reloadRecords()
    }

    private func reloadRecords() {
        records = Delimited.Records(lines, format)
        columnsFromText()
        rebuild()
    }

    func step(back: Bool) {
        endEditing(commit: false)
        applying = true
        if back { editor.undo(nil) } else { editor.redo(nil) }
        applying = false
        reloadRecords()
    }

    /// A click on a column's name, as in IDEA: by that column, then the other way, then as the file has them.
    func sort(column: Int) {
        endEditing(commit: true)
        if sorted?.column != column { sorted = (column, true) } else if sorted?.ascending == true { sorted = (column, false) } else { sorted = nil }
        rebuild(keepingSelection: true)
    }

    func sort(column: Int, ascending: Bool) {
        endEditing(commit: true)
        sorted = (column, ascending)
        rebuild(keepingSelection: true)
    }

    func unsorted() {
        guard sorted != nil else { return }
        sorted = nil
        rebuild(keepingSelection: true)
    }

    // MARK: The cursor and the choice

    /// The chosen cells: the rows and columns between the cursor and where the choice began.
    var chosen: (rows: ClosedRange<Int>, columns: ClosedRange<Int>) {
        (min(anchor.row, head.row)...max(anchor.row, head.row), min(anchor.column, head.column)...max(anchor.column, head.column))
    }

    func select(_ c: Cell, extending: Bool = false) {
        guard !order.isEmpty else { return }
        endEditing(commit: true)
        rowsChosen = false
        head = inSight(clamp(c), from: head.column)
        if !extending { anchor = head }
        canvas.reveal(head)
        canvas.redraw()
        onCursor?()
    }

    func selectRows(_ rows: ClosedRange<Int>) {
        guard !order.isEmpty else { return }
        endEditing(commit: true)
        anchor = clamp(Cell(row: rows.lowerBound, column: 0))
        head = clamp(Cell(row: rows.upperBound, column: columns - 1))
        rowsChosen = true
        canvas.redraw()
        onCursor?()
    }

    func selectColumn(_ column: Int) {
        guard !order.isEmpty else { return }
        endEditing(commit: true)
        anchor = clamp(Cell(row: 0, column: column))
        head = clamp(Cell(row: order.count - 1, column: column))
        rowsChosen = false
        canvas.redraw()
        onCursor?()
    }

    /// A hidden column is no place for the cursor: it goes on the way it was going to the next one in sight.
    private func inSight(_ c: Cell, from: Int) -> Cell {
        guard hidden.contains(c.column) else { return c }
        let way = c.column >= from ? 1 : -1
        var k = c.column
        while k >= 0, k < columns, hidden.contains(k) { k += way }
        if k < 0 || k >= columns { k = c.column; while k >= 0, k < columns, hidden.contains(k) { k -= way } }
        return Cell(row: c.row, column: min(max(k, 0), max(0, columns - 1)))
    }

    func move(rows: Int, columns by: Int, extending: Bool = false) { select(Cell(row: head.row + rows, column: head.column + by), extending: extending) }

    func focus() { canvas.window?.makeFirstResponder(canvas) }

    // MARK: Editing a cell

    /// A field over the cell, in the cell's own font: `typed` replaces what the cell holds, nil is to change it.
    /// (The field is AppKit's and lives for the seconds the typing takes; what stays on screen is ours.)
    func edit(_ c: Cell, typed: String? = nil) {
        guard !order.isEmpty, writable else { NSSound.beep(); return }
        if let typed, c == head, anchor != head {
            endEditing(commit: true)
            let active = inSight(head, from: head.column)
            canvas.reveal(active)
            open(active, text: typed, caretAtEnd: true)
            return
        }
        select(c)
        open(head, text: typed ?? value(line: order[head.row], column: head.column), caretAtEnd: typed != nil)
    }

    /// The same field over a column's name (row -1): the first line's cell, changed as any other is.
    func rename(column: Int) {
        guard hasHeader, writable, column < columns, !hidden.contains(column) else { NSSound.beep(); return }
        endEditing(commit: true)
        canvas.reveal(Cell(row: head.row, column: column))
        open(Cell(row: -1, column: column), text: titles[column], caretAtEnd: false)
    }

    private func open(_ cell: Cell, text: String, caretAtEnd: Bool) {
        let f = NSTextField(frame: canvas.frame(of: cell))
        f.font = canvas.font
        f.isBordered = false
        f.focusRingType = .none
        f.drawsBackground = false   // the canvas clears the cell under it
        f.textColor = canvas.ink
        f.cell?.usesSingleLineMode = true
        f.cell?.isScrollable = true
        f.stringValue = text
        f.delegate = self
        canvas.addSubview(f)
        field = f
        editing = cell
        canvas.window?.makeFirstResponder(f)
        if caretAtEnd { f.currentEditor()?.selectedRange = NSRange(location: (f.stringValue as NSString).length, length: 0) }
        canvas.redraw()
    }

    var isEditing: Bool { field != nil }
    var editingCell: Cell? { editing }
    var pendingFill: String? {
        guard let editing, editing.row >= 0, anchor != head else { return nil }
        return field?.stringValue
    }

    func controlTextDidChange(_ notification: Notification) {
        if anchor != head { canvas.redraw() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        endEditing(commit: false)
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard field != nil, let cell = editing else { return }
        let how = (notification.userInfo?["NSTextMovement"] as? Int).flatMap(NSTextMovement.init)
        endEditing(commit: true)
        guard cell.row >= 0 else { return }
        switch how {   // Return goes on down the column, Tab along the row
        case .return: select(Cell(row: cell.row + 1, column: cell.column))
        case .tab: select(Cell(row: cell.row, column: cell.column + 1))
        case .backtab: select(Cell(row: cell.row, column: cell.column - 1))
        default: break
        }
    }

    func endEditing(commit: Bool) {
        guard let f = field, let cell = editing else { return }
        field = nil
        editing = nil
        let text = f.stringValue
        f.delegate = nil
        let had = f.currentEditor() != nil
        f.removeFromSuperview()
        if commit, cell.row < 0 { retitle(column: cell.column, to: text) }
        else if commit, anchor != head { fillSelection(with: text) }
        else if commit { set(row: cell.row, column: cell.column, to: text) }
        if had { focus() }
        canvas.redraw()
    }

    /// One edit per contiguous run in the file, even for an entire column.
    /// Work backwards so replacing multiline values can't move the next run.
    private func fillSelection(with value: String) {
        guard writable, let written = format.written(value) else { NSSound.beep(); return }
        let (rows, cols) = chosen
        let replacement = Array(written.utf16)
        let runs = IndexSet(order[rows]).rangeView
        let extendTo = value.isEmpty ? 0 : cols.last { !hidden.contains($0) } ?? 0
        var reindex = replacement.contains(10)
        editor.asOneStep {
            for run in runs.reversed() {
                var result = [UInt16](), changed = false
                for record in run {
                    if record != run.lowerBound { result.append(10) }
                    let l = raw(record: record), cells = format.split(l)
                    let last = max(cells.count - 1, extendTo)
                    for column in 0...last {
                        if column > 0 { result.append(separator) }
                        let source = column < cells.count ? l[cells[column]] : l[l.endIndex...]
                        if cols.contains(column), !hidden.contains(column), format.read(source) != value {
                            result.append(contentsOf: replacement)
                            changed = true
                            if source.contains(10) { reindex = true }
                        } else { result.append(contentsOf: source) }
                    }
                }
                if changed {
                    write(Pos(line(of: run.lowerBound), 0), end(run.upperBound - 1), with: String(decoding: result, as: UTF16.self))
                }
            }
        }
        if reindex {
            let previous = records.count
            records = Delimited.Records(lines, format)
            if records.count != previous { rebuild() }
        }
        onCursor?()
    }

    /// Replace the field's whole source range, even when its opening and closing quotes are on different lines.
    func set(row: Int, column: Int, to value: String) {
        guard order.indices.contains(row), (0..<columns).contains(column) else { return }
        put(record: order[row], column: column, value: value)
    }

    func retitle(column: Int, to name: String) {
        guard hasHeader, column < columns else { return }
        put(record: 0, column: column, value: name)
        columnsFromText()
    }

    private func put(record: Int, column: Int, value: String) {
        guard writable else { NSSound.beep(); return }
        let l = raw(record: record), cells = format.split(l)
        let range = column < cells.count ? cells[column] : l.count..<l.count
        guard format.read(l[range]) != value else { return }
        guard let written = format.written(value) else { NSSound.beep(); return }
        let padding = max(0, column - cells.count + 1)
        let text = String(repeating: String(decoding: [separator], as: UTF16.self), count: padding) + written
        let before = lines.count
        write(position(range.lowerBound, in: record), position(range.upperBound, in: record), with: text)
        records.shift(after: record, by: lines.count - before)
        canvas.redraw()
        onCursor?()
    }

    /// Every change of the text this table makes: while it is under way the table does not take it for another's.
    private func write(_ a: Pos, _ b: Pos, with text: String) {
        guard writable else { NSSound.beep(); return }
        applying = true
        editor.replace(a, b, with: text)
        applying = false
    }

    /// The first character of the value. Preserve a more precise position on a round trip
    /// from the source. A ragged record may not yet have a field at this column.
    var sourcePosition: Pos? {
        guard order.indices.contains(head.row) else { return nil }
        let record = order[head.row], l = raw(record: record)
        let cells = format.split(l)
        guard head.column < cells.count else { return end(record) }
        let range = cells[head.column]
        let quoted = format.quoted(l[range])
        let start = position(range.lowerBound + (quoted ? 1 : 0), in: record)
        let stop = position(range.upperBound - (quoted ? 1 : 0), in: record)
        return (start...stop).contains(editor.caret) ? editor.caret : start
    }

    /// The editor's caret went somewhere — Find's next match, an undo: the cursor goes to the cell that is there.
    func follow(_ pos: Pos, reveal: Bool = false) {
        guard !applying, field == nil, let record = records.containing(pos.line), let row = order.firstIndex(of: record) else { return }
        let cells = format.split(raw(record: record)), at = offset(of: pos, in: record)
        let column = cells.firstIndex { at <= $0.upperBound } ?? max(0, cells.count - 1)
        if reveal, hidden.remove(column) != nil { canvas.columnsChanged() }
        if reveal || Cell(row: row, column: column) != head || anchor != head { select(Cell(row: row, column: column)) }
    }

    /// Delete: the chosen cells are emptied; the rows stay.
    func clear() {
        guard writable else { NSSound.beep(); return }
        let (rows, cols) = chosen
        editor.asOneStep { for r in rows where r < order.count { for c in cols { set(row: r, column: c, to: "") } } }
    }

    // MARK: Rows

    func rowMenu() -> NSMenu {
        let menu = NSMenu()
        for (title, action) in [(String(localized: .sheetAddRowAbove), #selector(addAbove)), (String(localized: .sheetAddRowBelow), #selector(addBelow))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: .sheetDeleteRows), action: #selector(deleteRows), keyEquivalent: "").target = self
        return menu
    }

    // MARK: Format

    var warning: String? { records.complete ? nil : String(localized: .sheetUnclosed) }
    private var writable: Bool { records.complete && !editor.readOnly }
    var onFormat: ((Pos?) -> Void)?

    func formatMenu(includeHeader: Bool = true) -> NSMenu {
        let menu = NSMenu()
        func option(_ id: String, _ title: String, _ action: Selector, _ mark: UInt16?, _ selected: UInt16?) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.identifier = NSUserInterfaceItemIdentifier(id)
            item.tag = Int(mark ?? 0)
            item.target = self
            item.state = selected == mark ? .on : .off
        }
        let separators: [(String, String, UInt16)] = [
            ("comma", String(localized: .sheetComma), 44), ("semicolon", String(localized: .sheetSemicolon), 59),
            ("tab", String(localized: .sheetTab), 9), ("pipe", String(localized: .sheetPipe), 124)
        ]
        if let warning { menu.addItem(.sectionHeader(title: warning)) }
        menu.addItem(.sectionHeader(title: String(localized: .sheetSeparator)))
        let detected = separators.first { $0.2 == separator }?.1 ?? ""
        let automatic = String(localized: .sheetAutomatic) + (editor.sheetSeparator == nil ? " — " + detected : "")
        option("auto", automatic, #selector(menuSeparator(_:)), nil, editor.sheetSeparator)
        for (id, name, mark) in separators { option(id, name, #selector(menuSeparator(_:)), mark, editor.sheetSeparator) }
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: String(localized: .sheetQuote)))
        option("double", String(localized: .sheetDoubleQuote), #selector(menuQuote(_:)), 34, format.quote)
        option("single", String(localized: .sheetSingleQuote), #selector(menuQuote(_:)), 39, format.quote)
        option("none", String(localized: .sheetNoQuotes), #selector(menuQuote(_:)), nil, format.quote)
        guard includeHeader else { return menu }
        menu.addItem(.separator())
        let header = menu.addItem(withTitle: String(localized: .sheetFirstRowIsHeader), action: #selector(menuHeader(_:)), keyEquivalent: "")
        header.target = self
        header.state = hasHeader ? .on : .off
        return menu
    }

    @objc private func menuSeparator(_ item: NSMenuItem) {
        endEditing(commit: true)
        editor.sheetSeparator = item.tag == 0 ? nil : UInt16(item.tag)
        onFormat?(sourcePosition)
    }

    @objc private func menuQuote(_ item: NSMenuItem) {
        endEditing(commit: true)
        editor.sheetQuote = item.tag == 0 ? nil : UInt16(item.tag)
        onFormat?(sourcePosition)
    }

    // MARK: Columns

    /// A right click on a column's name (nil: on the corner): its sorting, its name, its place in the file, whether it is in sight.
    func headerMenu(column: Int?) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ action: Selector, enabled: Bool = true, on: Bool = false) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.tag = column ?? -1
            item.isEnabled = enabled
            item.state = on ? .on : .off
        }
        if let column {
            add(String(localized: .sheetSortAscending), #selector(menuSortUp(_:)), on: sorted?.column == column && sorted?.ascending == true)
            add(String(localized: .sheetSortDescending), #selector(menuSortDown(_:)), on: sorted?.column == column && sorted?.ascending == false)
        }
        add(String(localized: .sheetClearSorting), #selector(menuUnsorted(_:)), enabled: sorted != nil)
        menu.addItem(.separator())
        if let column {
            add(String(localized: .sheetRenameColumn), #selector(menuRename(_:)), enabled: writable && hasHeader)
            add(String(localized: .sheetInsertColumnLeft), #selector(menuInsertLeft(_:)), enabled: writable)
            add(String(localized: .sheetInsertColumnRight), #selector(menuInsertRight(_:)), enabled: writable)
            add(String(localized: .sheetDeleteColumn), #selector(menuDeleteColumn(_:)), enabled: writable && columns > 1)
            menu.addItem(.separator())
            add(String(localized: .sheetHideColumn), #selector(menuHide(_:)), enabled: columns - hidden.count > 1)
            _ = column
        }
        add(String(localized: .sheetShowAllColumns), #selector(menuShowAll(_:)), enabled: !hidden.isEmpty)
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: .sheetFormat), action: nil, keyEquivalent: "").submenu = formatMenu(includeHeader: false)
        add(String(localized: .sheetFirstRowIsHeader), #selector(menuHeader(_:)), on: hasHeader)
        return menu
    }

    @objc private func menuSortUp(_ item: NSMenuItem) { sort(column: item.tag, ascending: true) }
    @objc private func menuSortDown(_ item: NSMenuItem) { sort(column: item.tag, ascending: false) }
    @objc private func menuUnsorted(_ item: NSMenuItem) { unsorted() }
    @objc private func menuRename(_ item: NSMenuItem) { rename(column: item.tag) }
    @objc private func menuInsertLeft(_ item: NSMenuItem) { insertColumn(at: item.tag) }
    @objc private func menuInsertRight(_ item: NSMenuItem) { insertColumn(at: item.tag + 1) }
    @objc private func menuDeleteColumn(_ item: NSMenuItem) { deleteColumn(item.tag) }
    @objc private func menuHide(_ item: NSMenuItem) { hide(column: item.tag) }
    @objc private func menuShowAll(_ item: NSMenuItem) { showAllColumns() }
    @objc private func menuHeader(_ item: NSMenuItem) { setHeader(!hasHeader) }

    func hide(column: Int) {
        guard column < columns, columns - hidden.count > 1, !hidden.contains(column) else { return }
        endEditing(commit: true)
        hidden.insert(column)
        canvas.columnsChanged()
        head = inSight(head, from: head.column); anchor = head
        onCursor?()
    }

    func showAllColumns() {
        hidden.removeAll()
        canvas.columnsChanged()
    }

    /// Whether the first line names the columns. Kept with the editor: the table is made anew when its tab comes back.
    func setHeader(_ on: Bool) {
        guard on != hasHeader else { return }
        endEditing(commit: true)
        editor.sheetHasHeader = on
        columnsFromText()
        rebuild()
    }

    /// An empty column before the k-th — a separator more in every line. One change of the text, one step to undo.
    func insertColumn(at k: Int) {
        guard writable else { NSSound.beep(); return }
        rewrite { cells in cells.insert([], at: min(k, cells.count)) }
        hidden = Set(hidden.map { $0 >= k ? $0 + 1 : $0 })
        if let by = sorted, by.column >= k { sorted = (by.column + 1, by.ascending) }
        canvas.shiftColumns(at: k, by: 1)
        columnsFromText()
        rebuild()
        select(Cell(row: head.row, column: k))
    }

    /// The k-th cell of every line, and its separator, gone.
    func deleteColumn(_ k: Int) {
        guard columns > 1, k < columns else { NSSound.beep(); return }
        guard writable else { NSSound.beep(); return }
        rewrite { cells in if k < cells.count, cells.count > 1 { cells.remove(at: k) } else if k < cells.count { cells[k] = [] } }
        hidden = Set(hidden.filter { $0 != k }.map { $0 > k ? $0 - 1 : $0 })
        if let by = sorted { sorted = by.column == k ? nil : (by.column > k ? by.column - 1 : by.column, by.ascending) }
        canvas.shiftColumns(at: k, by: -1)
        columnsFromText()
        rebuild()
        select(Cell(row: head.row, column: min(k, columns - 1)))
    }

    /// Every line's cells through `change`, written back as one edit. (An empty line stays empty.)
    private func rewrite(_ change: (inout [[UInt16]]) -> Void) {
        guard writable, last > 0 else { NSSound.beep(); return }
        endEditing(commit: true)
        var text = [UInt16]()
        for line in 0..<last {
            if line > 0 { text.append(10) }
            let l = raw(record: line)
            if l.isEmpty { continue }
            var cells = format.split(l).map { Array(l[$0]) }
            change(&cells)
            for (i, cell) in cells.enumerated() {
                if i > 0 { text.append(separator) }
                text.append(contentsOf: cell)
            }
        }
        write(Pos(0, 0), end(last - 1), with: String(decoding: text, as: UTF16.self))
        records = Delimited.Records(lines, format)
    }

    @objc private func addAbove() { add(below: false) }
    @objc private func addBelow() { add(below: true) }

    /// An empty row — a line of separators — beside the cursor's in the file; with no rows, at the end.
    func add(below: Bool, row chosen: Int? = nil) {
        guard writable else { NSSound.beep(); return }
        endEditing(commit: true)
        let row = order.isEmpty ? -1 : (chosen ?? head.row)
        let line = row >= 0 && row < order.count ? order[row] : last - 1
        let empty = String(repeating: String(decoding: [separator], as: UTF16.self), count: max(0, columns - 1))
        if below || row < 0 { write(end(line), end(line), with: "\n" + empty) }
        else { write(Pos(self.line(of: line), 0), Pos(self.line(of: line), 0), with: empty + "\n") }
        let new = below || row < 0 ? line + 1 : line
        reloadRecords()
        if let at = order.firstIndex(of: new) { select(Cell(row: at, column: head.column)) }
    }

    @objc private func deleteRows() { delete(rows: IndexSet(integersIn: chosen.rows)) }
    /// Rows chosen whole, by their numbers: Delete then is of the rows, not of what their cells hold.
    private(set) var rowsChosen = false

    /// From the keys: the chosen rows go — once it is said that they are to.
    func deleteChosen() {
        guard !order.isEmpty, writable, canvas.window != nil else { NSSound.beep(); return }
        endEditing(commit: true)
        let rows = IndexSet(integersIn: chosen.rows)
        canvas.reveal(head)
        Popup.Question.ask(String(localized: .sheetDeleteRowsQuestion(rows.count)), confirm: String(localized: .actionDelete), destructive: true,
                           under: canvas.band(rows: chosen.rows), of: canvas) { [weak self] in self?.delete(rows: rows) }
    }

    private func text(line: Int) -> String { String(decoding: raw(record: line), as: UTF16.self) }

    /// Duplicate Line, of rows: a copy of each chosen row under it in the file; the cursor goes to the last copy.
    func duplicate() {
        guard !order.isEmpty, writable else { NSSound.beep(); return }
        endEditing(commit: true)
        let chosenLines = chosen.rows.map { order[$0] }.sorted(by: >), column = head.column
        editor.asOneStep {
            for record in chosenLines { write(end(record), end(record), with: "\n" + text(line: record)) }
        }
        reloadRecords()
        // (each copy pushed the lines below it one down: the lowest chosen line's copy is that many further)
        if let low = chosenLines.first, let at = order.firstIndex(of: low + chosenLines.count) { select(Cell(row: at, column: column)) }
    }

    /// Move Line Up and Down, of rows: the chosen rows change places with the one above or below them in the file.
    /// Sorted, the table is not in the file's order, and there is no "above" to move to.
    func moveRows(_ d: Int) {
        let rows = chosen.rows
        guard !order.isEmpty, writable, sorted == nil else { NSSound.beep(); return }
        endEditing(commit: true)
        let first = order[rows.lowerBound], end = order[rows.upperBound]
        let block = (first...end).map { text(line: $0) }.joined(separator: "\n")
        if d < 0 {
            guard first > firstRow else { return }   // (line 0 names the columns)
            write(Pos(line(of: first - 1), 0), self.end(end), with: block + "\n" + text(line: first - 1))
        } else {
            guard end + 1 < last else { return }
            write(Pos(line(of: first), 0), self.end(end + 1), with: text(line: end + 1) + "\n" + block)
        }
        let a = anchor, h = head
        reloadRecords()
        anchor = clamp(Cell(row: a.row + d, column: a.column))
        head = clamp(Cell(row: h.row + d, column: h.column))
        canvas.reveal(head)
        canvas.redraw()
        onCursor?()
    }

    func delete(rows: IndexSet) {
        guard writable else { NSSound.beep(); return }
        endEditing(commit: false)
        editor.asOneStep {
            for record in rows.filter({ $0 < order.count }).map({ order[$0] }).sorted(by: >) {
                let start = Pos(line(of: record), 0), next = line(of: record + 1)
                if next < lines.count { write(start, Pos(next, 0), with: "") }
                else { write(record > 0 ? end(record - 1) : start, end(record), with: "") }
            }
        }
        reloadRecords()
        select(head)
    }

    // MARK: The pasteboard

    /// The chosen cells as a spreadsheet takes them: a row a line, tabs between the cells.
    func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(chosenText, forType: .string)
    }

    var chosenText: String {
        let (rows, cols) = chosen
        return rows.filter { $0 < order.count }.map { r in
            cols.map { Delimited.clipboard.written(value(line: order[r], column: $0))! }.joined(separator: "\t")
        }.joined(separator: "\n")
    }

    func paste() {
        if let text = NSPasteboard.general.string(forType: .string) { paste(text) }
    }

    func paste(_ text: String) {
        guard !order.isEmpty, writable else { return }
        let from = Cell(row: chosen.rows.lowerBound, column: chosen.columns.lowerBound)
        let source = TextBuffer(string: text), rows = Delimited.Records(source.lines, .clipboard)
        func visit(_ accept: (Int, Int, String) -> Bool) -> Bool {
            for i in 0..<min(rows.count, order.count - from.row) {
                let last = rows.line(i + 1) - 1
                let l = source.text(Pos(rows.line(i), 0), Pos(last, source.lines.length(last)))
                let cells = Delimited.clipboard.split(l)
                for k in 0..<min(cells.count, columns - from.column) {
                    if !accept(from.row + i, from.column + k, Delimited.clipboard.read(l[cells[k]])) { return false }
                }
            }
            return true
        }
        if format.quote == nil, !visit({ format.written($2) != nil }) { NSSound.beep(); return }
        editor.asOneStep { _ = visit { set(row: $0, column: $1, to: $2); return true } }
    }

    /// Debug: the size, the order, the cursor, the first rows.
    var summary: String {
        let rows = order.prefix(4).map { line in "\(self.line(of: line) + 1): " + (0..<columns).map { value(line: line, column: $0) }.joined(separator: " · ") }
        let names = titles.joined(separator: " · ").replacingOccurrences(of: "\n", with: "↵")
        return "\(order.count) rows, \(columns) columns [\(names)]" + (sorted.map { " by \($0.column)\($0.ascending ? "↑" : "↓")" } ?? "")
            + (hasHeader ? "" : " no header") + (hidden.isEmpty ? "" : " hidden \(hidden.sorted().map { $0 + 1 })")
            + " at \(head.row + 1):\(head.column + 1)" + (anchor != head ? " from \(anchor.row + 1):\(anchor.column + 1)" : "") + " top \(canvas.topRow + 1) | " + rows.joined(separator: " | ").replacingOccurrences(of: "\n", with: "↵")
    }
}

/// The table on screen: a Metal layer of its own, filled by the editor's renderer — rectangles and the glyphs of the
/// shared atlas, in one pass. Everything is in pixels, as in the editor. The cells scroll under the columns' names
/// and beside the rows' numbers; only what is in sight is laid out, however many rows the file has.
@MainActor final class SheetCanvas: MetalCanvas {
    weak var sheet: Sheet?
    fileprivate var scrollX = 0, scrollY = 0
    private var widths = [Int](), edges = [0]     // each column's width, and where each begins (and the last ends)
    fileprivate var resized = [Int: Int]()            // the columns dragged to a width of their own

    // MARK: Measures (pixels)

    private var cw: Int { atlas.cellW }
    private var ch: Int { atlas.cellH }
    /// The look every table has (a Markdown page's too): its measures and grounds are not this view's to choose.
    private var look: TableLook { TableLook(scale: scale, cellH: ch, theme: theme) }
    private var pad: Int { look.pad }
    private var rowH: Int { look.rowH }
    private var headH: Int { look.headH }
    private var gutterW: Int { max(3, String(sheet?.lineCount ?? 0).count) * cw + 2 * pad }
    private var hair: Int { look.hair }
    private var rowCount: Int { sheet?.order.count ?? 0 }
    private var contentW: Int { edges.last ?? 0 }
    private var contentH: Int { rowCount * rowH }

    var topRow: Int { scrollY / max(1, rowH) }

    override func styleChanged(atlasChanged: Bool) {
        if atlasChanged { resized.removeAll(); layoutColumns() }
    }

    override func sizeChanged() { window?.invalidateCursorRects(for: self) }

    /// The sheet has other columns, or other text in them.
    func columnsChanged() {
        guard atlas != nil else { return }
        layoutColumns()
        redraw()
    }

    /// A column came or went at k: the widths dragged out belong to the columns they were dragged on.
    func shiftColumns(at k: Int, by d: Int) {
        var moved = [Int: Int]()
        for (c, w) in resized where d > 0 || c != k { moved[c >= k + (d < 0 ? 1 : 0) ? c + d : c] = w }
        resized = moved
    }

    private func layoutColumns() {
        let hidden = sheet?.hidden ?? []
        widths = (sheet?.measure ?? []).enumerated().map { k, chars in hidden.contains(k) ? 0 : resized[k] ?? min(chars, 48) * cw + 2 * pad }
        var x = 0
        edges = [0] + widths.map { x += $0; return x }
    }

    // MARK: What is drawn

    @inline(__always) private func rect(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ color: UInt32) {
        guard w > 0, h > 0 else { return }
        inst.append(Instance(x: Float(x), y: Float(y), w: Float(w), h: Float(h), u: -1, v: 0, color: color))
    }

    @inline(__always) private func glyph(_ x: Int, _ y: Int, _ c: UInt16, _ lo: UInt16, _ color: UInt32, _ style: UInt8) {
        let s = atlas.slot(c, lo, style: style)
        inst.append(Instance(x: Float(x), y: Float(y), w: Float(lo == 0 && !isWideUnit(c) ? cw : cw * 2), h: Float(ch),
                             u: s.u, v: s.v, color: s.picture ? 0xFFFF_FFFF : color, pad: s.picture ? 1 : 0))
    }

    /// A cell's text from x, in a cell `width` wide: what does not fit ends in an ellipsis. `right`: set against the right edge.
    private func text(_ string: String, _ x: Int, _ y: Int, width: Int, _ color: UInt32, style: UInt8 = 0, right: Bool = false) {
        let units = Array(string.utf16), room = max(0, (width - 2 * pad) / cw)
        guard !units.isEmpty, room > 0 else { return }
        var cells = [(UInt16, UInt16, Int)]()   // a character (or a pair of units) and the cells it takes
        var i = 0, used = 0
        while i < units.count {
            let c = units[i]
            if c == 0xFE0F { i += 1; continue }
            let pair = c & 0xFC00 == 0xD800 && i + 1 < units.count
            let wide = pair || isWideUnit(c)
            cells.append((c == 9 ? 32 : c == 10 ? 0x21B5 : c, pair ? units[i + 1] : 0, wide ? 2 : 1))
            used += wide ? 2 : 1
            i += pair ? 2 : 1
        }
        if let cut = TableLook.kept(cells.map(\.2), room: room) {   // cut to the room, the last cell an ellipsis
            cells = Array(cells[..<cut.count]) + [(0x2026, 0, 1)]
            used = cut.cells + 1
        }
        var at = right ? x + width - pad - used * cw : x + pad
        let top = y + (rowH - ch) / 2
        for (c, lo, n) in cells {
            if at + n * cw > 0 && at < viewW && c != 32 { glyph(at, top, c, lo, color, style) }
            at += n * cw
        }
    }

    private func tinted(_ color: UInt32, _ alpha: UInt32) -> UInt32 { color & 0x00FF_FFFF | alpha << 24 }

    private var band: UInt32 { look.band }

    private func clampScroll() {
        scrollX = min(max(scrollX, 0), max(0, contentW - (viewW - gutterW)))
        scrollY = min(max(scrollY, 0), max(0, contentH + rowH - (viewH - headH)))
    }

    override func build() {
        inst.removeAll(keepingCapacity: true)
        guard let s = sheet, atlas != nil else { return }
        clampScroll()
        let g = gutterW, h = headH, rule = look.rule, accent = theme.link
        let focused = window?.isKeyWindow == true && (window?.firstResponder === self || s.isEditing)
        let x0 = g - scrollX, y0 = h - scrollY
        let rows = rowCount
        let firstRow = max(0, scrollY / rowH), lastRow = min(rows - 1, (scrollY + viewH - h) / rowH)
        let columns = widths.count
        let firstColumn = edges.lastIndex { $0 <= scrollX }.map { min($0, max(0, columns - 1)) } ?? 0
        var lastColumn = firstColumn
        while lastColumn + 1 < columns, edges[lastColumn + 1] < scrollX + viewW - g { lastColumn += 1 }
        let (chosenRows, chosenColumns) = s.chosen
        let preview = s.pendingFill
        let found = s.editor.matches
        let many = s.anchor != s.head

        if rows > 0, columns > 0, firstRow <= lastRow {
            // The cursor's row, as IDEA marks the current one, and the chosen cells over it.
            rect(g, y0 + s.head.row * rowH, min(viewW, x0 + contentW) - g, rowH, theme.currentLine)
            if many {
                let x = x0 + edges[chosenColumns.lowerBound], y = y0 + chosenRows.lowerBound * rowH
                rect(x, y, edges[chosenColumns.upperBound + 1] - edges[chosenColumns.lowerBound], (chosenRows.count) * rowH, tinted(accent, focused ? 0x30 : 0x1C))
            }
            for r in firstRow...lastRow {
                let l = s.raw(row: r), cells = s.format.split(l), y = y0 + r * rowH, record = s.order[r]
                // What Find found, as in the text: a wash under the piece of the cell that matches.
                var mi = s.editor.matchIndex(atOrAfter: Pos(s.line(of: record), 0))
                while mi < found.count, found[mi].line < s.line(of: record + 1) {
                    let m = found[mi], base = s.offset(of: Pos(m.line, 0), in: record)
                    mi += 1
                    guard let c = cells.firstIndex(where: { base + m.start >= $0.lowerBound && base + m.start <= $0.upperBound }), c >= firstColumn, c <= lastColumn, widths[c] > 0 else { continue }
                    if preview != nil, chosenRows.contains(r), chosenColumns.contains(c) { continue }
                    let cell = l[cells[c]], shown = Array(s.format.read(cell).utf16)
                    let a = s.format.shown(cell, base + m.start - cells[c].lowerBound), b = s.format.shown(cell, min(base + m.end, cells[c].upperBound) - cells[c].lowerBound)
                    let from = displayWidth(shown.prefix(a)) * cw, to = displayWidth(shown.prefix(max(a, b))) * cw, room = widths[c] - 2 * pad
                    rect(x0 + edges[c] + pad + min(from, room), y + (rowH - ch) / 2, min(to, room) - min(from, room), ch, theme.searchMatch)
                }
                for c in firstColumn...lastColumn where widths[c] > 0 && s.editingCell != Sheet.Cell(row: r, column: c) {
                    if let preview, chosenRows.contains(r), chosenColumns.contains(c) {
                        text(preview, x0 + edges[c], y, width: widths[c], theme.fg)
                    } else if c < cells.count, !cells[c].isEmpty {
                        text(s.format.read(l[cells[c]]), x0 + edges[c], y, width: widths[c], theme.fg)
                    }
                }
                rect(g, y + rowH - hair, min(viewW, x0 + contentW) - g, hair, rule)
            }
            let bottom = min(viewH, y0 + rows * rowH)
            for c in firstColumn...lastColumn where widths[c] > 0 { rect(x0 + edges[c + 1] - hair, h, hair, bottom - h, rule) }
            // The cursor: the one cell the keys act on.
            let active = preview == nil ? s.head.column : s.editingCell?.column ?? s.head.column
            let cx = x0 + edges[active], cy = y0 + s.head.row * rowH, cwidth = widths[active], t = max(2, Int(scale))
            let stroke = tinted(accent, focused ? 0xFF : 0x70)
            if s.isEditing { rect(cx, cy, cwidth - hair, rowH - hair, theme.bg) }   // the page under the field typed in
            rect(cx, cy, cwidth - hair, t, stroke); rect(cx, cy + rowH - hair - t, cwidth - hair, t, stroke)
            rect(cx, cy, t, rowH - hair, stroke); rect(cx + cwidth - hair - t, cy, t, rowH - hair, stroke)
        }

        // The rows' numbers in the file, over the cells that scroll under them sideways.
        rect(0, h, g, viewH - h, band)
        if rows > 0, firstRow <= lastRow {
            for r in firstRow...lastRow {
                let on = chosenRows.contains(r)
                if on { rect(0, y0 + r * rowH, g - hair, rowH, tinted(accent, 0x18)) }
                text(String(s.line(of: s.order[r]) + 1), 0, y0 + r * rowH, width: g, tinted(theme.fg, on ? 0xC8 : 0x66), right: true)
            }
        }
        rect(g - hair, h, hair, viewH - h, rule)

        // The columns' names, over the cells that scroll under them.
        rect(0, 0, viewW, h, band)
        if columns > 0 {
            for c in firstColumn...lastColumn {
                let x = x0 + edges[c], on = many ? chosenColumns.contains(c) : c == s.head.column
                if on && rows > 0 { rect(max(x, g), 0, min(widths[c], x + widths[c] - g), h - hair, tinted(accent, 0x18)) }
                let by = s.sorted?.column == c
                let title = (c < s.titles.count ? s.titles[c] : "") + (by ? (s.sorted?.ascending == true ? " ↑" : " ↓") : "")
                if widths[c] == 0 { continue }
                if s.editingCell != Sheet.Cell(row: -1, column: c) { text(title, x, (h - rowH) / 2, width: widths[c], theme.fg, style: by ? Kind.bold : 0) }
                rect(x + widths[c] - hair, 0, hair, h, rule)
            }
        }
        rect(0, 0, g, h, band)                      // the corner, over the names that scroll under it
        rect(g - hair, 0, hair, h, rule)
        rect(0, h - hair, viewW, hair, look.headRule)

        // Where in the rows and the columns the view is: the editor's own scroll bar, down the side and along the foot.
        if let thumb = thumbDown { inst.append(contentsOf: barDown.fill(edge: viewW, thumb: thumb, ink: theme.fg, scale: scale)) }
        if let thumb = thumbAcross { inst.append(contentsOf: barAcross.fill(edge: viewH, thumb: thumb, ink: theme.fg, scale: scale, across: true)) }
    }

    // MARK: Scroll bars (the editor's: Scrolling.swift)

    private var barDown = ScrollBar(), barAcross = ScrollBar()
    private var thumbDown: (at: Int, length: Int)? {
        ScrollBar.thumb(content: contentH + rowH, room: viewH - headH, offset: scrollY, origin: headH, scale: scale)
    }
    private var thumbAcross: (at: Int, length: Int)? {
        ScrollBar.thumb(content: contentW, room: viewW - gutterW, offset: scrollX, origin: gutterW, scale: scale)
    }

    /// Which bar the pointer is over: 1 the one down the side, 2 the one along the foot, 0 neither.
    private func barUnder(_ event: NSEvent) -> Int {
        let p = convert(event.locationInWindow, from: nil), x = Int(p.x * scale), y = Int(p.y * scale), reach = ScrollBar.reach(scale)
        if thumbDown != nil, x >= viewW - reach, y >= headH { return 1 }
        if thumbAcross != nil, y >= viewH - reach, x >= gutterW { return 2 }
        return 0
    }

    private func dragBars(_ event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let thumb = thumbDown, let to = barDown.offset(pointer: Int(p.y * scale), thumb: thumb.length, content: contentH + rowH, room: viewH - headH, origin: headH) { scrollY = to }
        if let thumb = thumbAcross, let to = barAcross.offset(pointer: Int(p.x * scale), thumb: thumb.length, content: contentW, room: viewW - gutterW, origin: gutterW) { scrollX = to }
        clampScroll()
        window?.invalidateCursorRects(for: self)
        redraw()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let over = barUnder(event)
        guard (over == 1) != barDown.hover || (over == 2) != barAcross.hover else { return }
        barDown.hover = over == 1
        barAcross.hover = over == 2
        redraw()
    }

    override func mouseExited(with event: NSEvent) {
        if barDown.hover || barAcross.hover { barDown.hover = false; barAcross.hover = false; redraw() }
    }

    // MARK: Where things are

    /// The cell's place in the view, in points: where the field that edits it goes.
    func frame(of c: Sheet.Cell) -> NSRect {
        clampScroll()
        // The field's text where the cell's glyphs were: it insets its text by 2 pt and sets the line at its top;
        // ours stands `pad` in, the font's own height centred in the atlas's cell.
        let x = gutterW - scrollX + edges[c.column] + pad
        let y = (c.row < 0 ? (headH - rowH) / 2 : headH - scrollY + c.row * rowH) + (rowH - ch) / 2   // (row -1: the column's name)
        let f = font, natural = f.ascender - f.descender + f.leading
        return NSRect(x: CGFloat(x) / scale - 2, y: CGFloat(y) / scale + ((CGFloat(ch) / scale - natural) / 2).rounded(.down),
                      width: CGFloat(widths[c.column] - pad) / scale - 2, height: ceil(natural) + 1)
    }

    /// What of these rows is in sight, across the whole table shown, in points: where a question about them is asked.
    func band(rows: ClosedRange<Int>) -> NSRect {
        clampScroll()
        let top = max(headH, headH - scrollY + rows.lowerBound * rowH), bottom = min(viewH, headH - scrollY + (rows.upperBound + 1) * rowH)
        let right = min(viewW, gutterW - scrollX + contentW)
        return NSRect(x: 0, y: CGFloat(top) / scale, width: CGFloat(right) / scale, height: CGFloat(max(bottom - top, 0)) / scale)
    }

    /// Scrolls no further than it takes to bring the cell out from under the names, the numbers and the edges.
    func reveal(_ c: Sheet.Cell) {
        guard c.column < widths.count else { return }
        let left = edges[c.column], right = edges[c.column + 1], top = c.row * rowH, bottom = top + rowH
        if left < scrollX { scrollX = left } else if right > scrollX + viewW - gutterW { scrollX = right - (viewW - gutterW) }
        if top < scrollY { scrollY = top } else if bottom > scrollY + viewH - headH { scrollY = bottom - (viewH - headH) }
        clampScroll()
    }

    private enum Place { case cell(Sheet.Cell), name(Int), edge(Int), number(Int), corner, nowhere }

    private func place(_ event: NSEvent) -> Place {
        let p = convert(event.locationInWindow, from: nil), x = Int(p.x * scale), y = Int(p.y * scale)
        let inX = x - gutterW + scrollX, inY = y - headH + scrollY
        let column = x < gutterW || inX >= contentW ? nil : edges.lastIndex { $0 <= inX }.map { min($0, widths.count - 1) }
        let row = y < headH || inY < 0 || inY >= contentH ? nil : inY / rowH
        if y < headH {
            if x < gutterW { return .corner }
            if let c = (0..<widths.count).first(where: { abs(edges[$0 + 1] - inX) <= Int(4 * scale) }) { return .edge(c) }
            return column.map { .name($0) } ?? .nowhere
        }
        if x < gutterW { return row.map { .number($0) } ?? .nowhere }
        if let row, let column { return .cell(Sheet.Cell(row: row, column: column)) }
        return .nowhere
    }

    // MARK: The mouse

    private var dragging: (column: Int, from: CGFloat, width: Int)?
    private var numbersFrom: Int?
    private var draggingCells = false

    override func resetCursorRects() {
        guard atlas != nil else { return }
        for c in 0..<widths.count {
            let x = CGFloat(gutterW - scrollX + edges[c + 1]) / scale
            if x > CGFloat(gutterW) / scale { addCursorRect(NSRect(x: x - 4, y: 0, width: 8, height: CGFloat(headH) / scale), cursor: .resizeLeftRight) }
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let s = sheet else { return }
        window?.makeFirstResponder(self)
        dragging = nil
        numbersFrom = nil
        draggingCells = false
        let p = convert(event.locationInWindow, from: nil)
        switch barUnder(event) {   // the bars lie over the cells: a press there is theirs
        case 1: if let thumb = thumbDown { s.endEditing(commit: true); barDown.take(pointer: Int(p.y * scale), thumb: thumb); dragBars(event) }; return
        case 2: if let thumb = thumbAcross { s.endEditing(commit: true); barAcross.take(pointer: Int(p.x * scale), thumb: thumb); dragBars(event) }; return
        default: break
        }
        switch place(event) {
        case .cell(let c):
            draggingCells = event.clickCount == 1
            if event.clickCount == 2 { s.edit(c) } else { s.select(c, extending: event.modifierFlags.contains(.shift)) }
        case .edge(let c):
            if event.clickCount == 2 { resized[c] = nil; layoutColumns(); redraw() }   // back to what its text asks for
            else { dragging = (c, convert(event.locationInWindow, from: nil).x, widths[c]) }
        case .name(let c):
            if event.modifierFlags.contains(.option) { s.selectColumn(c) } else { s.sort(column: c) }
        case .number(let r):
            numbersFrom = r
            s.selectRows(r...r)
        case .corner: s.unsorted()
        case .nowhere: break
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let s = sheet else { return }
        if barDown.grab != nil || barAcross.grab != nil { dragBars(event); return }
        let p = convert(event.locationInWindow, from: nil)
        if let d = dragging {
            resized[d.column] = max(4 * cw, d.width + Int((p.x - d.from) * scale))
            layoutColumns()
            redraw()
            return
        }
        let inY = Int(p.y * scale) - headH + scrollY, row = min(max(inY / max(1, rowH), 0), max(0, rowCount - 1))
        if let from = numbersFrom { s.selectRows(min(from, row)...max(from, row)); return }
        guard draggingCells else { return }   // a slight drag on a column name is still only a sort
        let inX = min(max(Int(p.x * scale) - gutterW + scrollX, 0), max(0, contentW - 1))
        let column = edges.lastIndex { $0 <= inX }.map { min($0, widths.count - 1) } ?? 0
        s.select(Sheet.Cell(row: row, column: column), extending: true)
    }

    override func mouseUp(with event: NSEvent) {
        if dragging != nil { window?.invalidateCursorRects(for: self) }
        if barDown.grab != nil || barAcross.grab != nil { barDown.grab = nil; barAcross.grab = nil; redraw() }
        dragging = nil
        numbersFrom = nil
        draggingCells = false
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let s = sheet else { return nil }
        switch place(event) {
        case .cell(let c): if !(s.chosen.rows.contains(c.row) && s.chosen.columns.contains(c.column)) { s.select(c) }
        case .number(let r): if !s.chosen.rows.contains(r) { s.selectRows(r...r) }
        case .name(let c): return s.headerMenu(column: c)
        case .corner: return s.headerMenu(column: nil)
        default: return nil
        }
        return s.rowMenu()
    }

    private var wheel = WheelAxis()   // one touch, one axis: the editor's own reading of it

    override func scrollWheel(with event: NSEvent) {
        let (dx, dy) = wheel.deltas(of: event)
        scroll(dx: dx, dy: dy, precise: event.hasPreciseScrollingDeltas)
    }

    private func scroll(dx: CGFloat, dy: CGFloat, precise: Bool) {
        sheet?.endEditing(commit: true)
        let k = precise ? scale : CGFloat(rowH)
        scrollY -= Int((dy * k).rounded())
        scrollX -= Int((dx * k).rounded())
        clampScroll()
        window?.invalidateCursorRects(for: self)
        drawWithScreen()
    }

    /// Debug: the bar down the side taken at its middle and dragged to `to` (0…1 of the track).
    func debugDragBar(to: Double) {
        guard let thumb = thumbDown else { return }
        barDown.grab = thumb.length / 2
        if let y = barDown.offset(pointer: headH + Int(to * Double(viewH - headH)), thumb: thumb.length, content: contentH + rowH, room: viewH - headH, origin: headH) { scrollY = y }
        barDown.grab = nil
        clampScroll()
        redraw()
    }

    /// Debug: the row at the top of the cells.
    func debugScroll(toRow row: Int) { scrollY = row * rowH; redraw() }

    // MARK: The keys

    override func becomeFirstResponder() -> Bool { redraw(); return true }
    override func resignFirstResponder() -> Bool { redraw(); return true }

    private var page_: Int { max(1, (viewH - headH) / max(1, rowH) - 1) }

    override func keyDown(with event: NSEvent) {
        // F2 opens the cell, as in IDEA.
        if event.keyCode == 120, let s = sheet { s.edit(s.head); return }
        interpretKeyEvents([event])
    }
    override func moveUp(_ sender: Any?) { sheet?.move(rows: -1, columns: 0) }
    override func moveDown(_ sender: Any?) { sheet?.move(rows: 1, columns: 0) }
    override func moveLeft(_ sender: Any?) { sheet?.move(rows: 0, columns: -1) }
    override func moveRight(_ sender: Any?) { sheet?.move(rows: 0, columns: 1) }
    override func moveUpAndModifySelection(_ sender: Any?) { sheet?.move(rows: -1, columns: 0, extending: true) }
    override func moveDownAndModifySelection(_ sender: Any?) { sheet?.move(rows: 1, columns: 0, extending: true) }
    override func moveLeftAndModifySelection(_ sender: Any?) { sheet?.move(rows: 0, columns: -1, extending: true) }
    override func moveRightAndModifySelection(_ sender: Any?) { sheet?.move(rows: 0, columns: 1, extending: true) }
    override func moveToBeginningOfLine(_ sender: Any?) { if let s = sheet { s.select(Sheet.Cell(row: s.head.row, column: 0)) } }
    override func moveToEndOfLine(_ sender: Any?) { if let s = sheet { s.select(Sheet.Cell(row: s.head.row, column: s.columns - 1)) } }
    override func moveToLeftEndOfLine(_ sender: Any?) { moveToBeginningOfLine(sender) }
    override func moveToRightEndOfLine(_ sender: Any?) { moveToEndOfLine(sender) }
    override func moveToBeginningOfDocument(_ sender: Any?) { if let s = sheet { s.select(Sheet.Cell(row: 0, column: s.head.column)) } }
    override func moveToEndOfDocument(_ sender: Any?) { if let s = sheet { s.select(Sheet.Cell(row: s.order.count - 1, column: s.head.column)) } }
    override func scrollToBeginningOfDocument(_ sender: Any?) { moveToBeginningOfDocument(sender) }
    override func scrollToEndOfDocument(_ sender: Any?) { moveToEndOfDocument(sender) }
    override func pageDown(_ sender: Any?) { sheet?.move(rows: page_, columns: 0) }
    override func pageUp(_ sender: Any?) { sheet?.move(rows: -page_, columns: 0) }
    override func scrollPageDown(_ sender: Any?) { pageDown(sender) }
    override func scrollPageUp(_ sender: Any?) { pageUp(sender) }
    override func insertTab(_ sender: Any?) { sheet?.move(rows: 0, columns: 1) }
    override func insertBacktab(_ sender: Any?) { sheet?.move(rows: 0, columns: -1) }
    override func insertNewline(_ sender: Any?) { if let s = sheet { s.edit(s.head) } }
    override func deleteBackward(_ sender: Any?) { if sheet?.rowsChosen == true { sheet?.deleteChosen() } else { sheet?.clear() } }
    override func deleteForward(_ sender: Any?) { deleteBackward(sender) }
    override func cancelOperation(_ sender: Any?) { if let s = sheet { s.select(s.head) } }
    override func insertText(_ insertString: Any) {   // typing over a cell replaces what it holds
        guard let s = sheet, let text = insertString as? String ?? (insertString as? NSAttributedString)?.string, !text.isEmpty else { return }
        s.edit(s.head, typed: text)
    }
    override func selectAll(_ sender: Any?) { if let s = sheet, !s.order.isEmpty { s.selectRows(0...(s.order.count - 1)) } }
    // The editor's commands on lines, by their own keys, are the table's on rows.
    @objc func duplicateLine(_ sender: Any?) { sheet?.duplicate() }
    @objc func deleteLine(_ sender: Any?) { sheet?.deleteChosen() }
    @objc func moveLineUp(_ sender: Any?) { sheet?.moveRows(-1) }
    @objc func moveLineDown(_ sender: Any?) { sheet?.moveRows(1) }
    @objc func startNewLine(_ sender: Any?) { sheet?.add(below: true) }
    @objc func startNewLineBefore(_ sender: Any?) { sheet?.add(below: false) }
    @objc func undo(_ sender: Any?) { sheet?.step(back: true) }
    @objc func redo(_ sender: Any?) { sheet?.step(back: false) }
    @objc func copy(_ sender: Any?) { sheet?.copy() }
    @objc func cut(_ sender: Any?) { sheet?.copy(); sheet?.clear() }
    @objc func paste(_ sender: Any?) { sheet?.paste() }
}
