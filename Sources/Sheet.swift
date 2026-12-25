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
    struct Records: Sendable {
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

        func raw(_ record: Int, in buffer: TextBuffer) -> [UInt16] {
            let first = line(record), last = line(record + 1) - 1
            if first == last { return buffer.lines[first] }
            return buffer.text(Pos(first, 0), Pos(last, buffer.lines.length(last)))
        }

        func value(_ record: Int, _ column: Int, in buffer: TextBuffer) -> String {
            let row = raw(record, in: buffer)
            var value = ""
            format.forEachField(row, columns: column...column) { _, range in value = format.read(row[range]) }
            return value
        }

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

    /// Scan through the last requested delimiter. Earlier fields affect quote state
    /// but need no stored ranges when the grid scrolls horizontally.
    func forEachField(_ line: [UInt16], columns: ClosedRange<Int> = 0...Int.max,
                      _ visit: (Int, Range<Int>) -> Void) {
        var column = 0, from = 0, scanner = Scanner()
        for (i, c) in line.enumerated() where scanner.take(c, quote: quote, delimiter: c == separator) {
            if column >= columns.lowerBound { visit(column, from..<i) }
            if column == columns.upperBound { return }
            column += 1
            from = i + 1
        }
        if column >= columns.lowerBound { visit(column, from..<line.count) }
    }

    func split(_ l: [UInt16]) -> [Range<Int>] {
        var out = [Range<Int>]()
        forEachField(l) { _, range in out.append(range) }
        return out
    }

    func quoted(_ cell: ArraySlice<UInt16>) -> Bool {
        quote != nil && cell.count >= 2 && cell.first == quote && cell.last == quote
    }

    /// A borrowed UTF-16 field. Collapse doubled quotes only as the display consumes them.
    struct Field: Sequence, IteratorProtocol {
        var units: ArraySlice<UInt16>
        let quote: UInt16?

        mutating func next() -> UInt16? {
            guard let c = units.popFirst() else { return nil }
            if c == quote, units.first == c { units.removeFirst() }
            return c
        }
    }

    func field(_ cell: ArraySlice<UInt16>) -> Field {
        if quoted(cell) { return Field(units: cell.dropFirst().dropLast(), quote: quote) }
        return Field(units: cell, quote: nil)
    }

    func read(_ cell: ArraySlice<UInt16>) -> String {
        let value = field(cell)
        if let quote = value.quote, value.units.contains(quote) {
            return String(decoding: Array(value), as: UTF16.self)
        }
        return String(decoding: value.units, as: UTF16.self)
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
/// a click on a column's name to sort by it. It is drawn by the editor's Metal renderer (`GridCanvas`): the same
/// atlas of glyphs, the same pass.
/// The text stays what the file is: a row is a record of the editor's buffer, read as it is shown, and a cell changed
/// is that range changed through the editor — its undo, its unsaved mark, its saving. The first line
/// names the columns. Sorting is of the view: it moves no line in the file.
@MainActor final class Sheet: NSObject {
    typealias Cell = GridCell

    let editor: EditorView
    let format: Delimited
    private var separator: UInt16 { format.separator }
    let canvas = GridCanvas()
    var view: NSView { canvas }

    private(set) var order = [Int]()                                  // a row of the table → its record in the file
    private(set) var sortOrder = [GridSort]()
    private(set) var titles = [String]()
    /// How many characters wide each column's text is, at the most, in the rows looked at: what its width is made from.
    private(set) var measure = [Int]()
    private(set) var applying = false                                // the change under way is this table's own
    private var lines: TextLines { editor.buffer.lines }

    /// The cell cursor and the cell the choice was begun at: one cell when they are the same.
    var selection = GridSelection()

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
        let sortOrder: [GridSort]
        let sortedOrder: [Int]?
        let pendingSort: Bool
        let hidden: Set<Int>
        let anchor, head: Cell
        let rowsChosen: Bool
        let scroll: (x: Int, y: Int), widths: [Int: Int], font: AtlasKey
    }

    func remember() {
        let pending = sorting
        cancelSort()
        guard showsCurrentBuffer else { return }
        editor.sheetPlace = Place(format: format, edits: editor.buffer.edits, sortOrder: sortOrder,
                                  sortedOrder: sortOrder.isEmpty ? nil : order, pendingSort: pending, hidden: hidden,
                                  anchor: anchor, head: head, rowsChosen: rowsChosen, scroll: (canvas.scrollX, canvas.scrollY),
                                  widths: canvas.resized, font: canvas.atlas.key)
    }

    init(editor: EditorView, separator: UInt16, prepared: Delimited.Records? = nil) {
        self.editor = editor
        self.source = editor.buffer
        format = Delimited(separator, quote: editor.sheetQuote)
        records = prepared ?? Delimited.Records(editor.buffer.lines, format)
        super.init()
        canvas.source = self
        editor.focusProxy = canvas
        editor.onMatchesShown = { [weak self] in self?.canvas.redraw() }
        let saved = editor.sheetPlace
        editor.sheetPlace = nil
        if let place = saved, place.format == format, place.edits == editor.buffer.edits {
            order = place.sortedOrder ?? []
            sortOrder = place.sortOrder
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
        if sortOrder.isEmpty || order.count != max(0, last - firstRow) { rebuild() }
        else if saved?.pendingSort == true { rebuild(keepingSelection: true) }
    }

    func line(of record: Int) -> Int { records.line(record) }

    private func end(_ record: Int) -> Pos {
        let i = line(of: record + 1) - 1
        return Pos(i, lines.length(i))
    }

    private func raw(record: Int) -> [UInt16] {
        records.raw(record, in: editor.buffer)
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
            let header = line == 0 && hasHeader
            format.forEachField(l, columns: 0...(count - 1)) { k, range in
                let cell = l[range]
                if header { titles[k] = format.read(cell) }
                measure[k] = max(measure[k], displayWidth(format.field(cell)) + (header ? 2 : 0))
            }
        }
        if !hasHeader { titles = (1...count).map { "C\($0)" }; measure = zip(measure, titles).map { max($0, $1.count + 2) } }
        hidden = hidden.filter { $0 < count }
        if hidden.count >= count { hidden.removeAll() }
        sortOrder.removeAll { $0.column >= count }
        canvas.columnsChanged()
    }

    func value(line: Int, column: Int) -> String {
        records.value(line, column, in: editor.buffer)
    }

    func raw(row: Int) -> [UInt16] { raw(record: order[row]) }

    func values(row: Int) -> [String] {
        let l = raw(row: row)
        return format.split(l).map { format.read(l[$0]) }
    }

    private var sortJob: Task<[Int]?, Never>?
    var sorting: Bool { sortJob != nil }
    var onSortBusy: ((Bool) -> Void)?

    deinit { sortJob?.cancel() }

    private func cancelSort() {
        guard let sortJob else { return }
        sortJob.cancel()
        self.sortJob = nil
        canvas.afterEditing = nil
        onSortBusy?(false)
    }

    nonisolated private static func number(_ text: String) -> Double? {
        if text.isEmpty { return nil }
        return Double(text.utf8.contains(44) ? text.replacingOccurrences(of: ",", with: ".") : text)
    }

    /// Sort distinct labels once, then compare their ranks. Limit the dictionary
    /// so columns with mostly unique values fall back to direct comparisons.
    nonisolated private static func textRanks(_ values: [(String, Double?)]) throws -> [Int]? {
        guard values.count > 512 else { return nil }
        let limit = min(4096, values.count / 8)
        var ids = [String: Int](), labels = [String](), rows = [Int]()
        for (i, value) in values.enumerated() {
            if i & 511 == 0 { try Task.checkCancellation() }
            let text = value.0
            if let id = ids[text] {
                // Swift equates canonically equivalent spellings. Leave their ordering to Finder.
                guard labels[id].utf8.elementsEqual(text.utf8) else { return nil }
                rows.append(id)
            } else {
                guard labels.count < limit else { return nil }
                ids[text] = labels.count
                rows.append(labels.count)
                labels.append(text)
            }
        }
        let sorted = try labels.indices.sorted {
            try Task.checkCancellation()
            return labels[$0].localizedStandardCompare(labels[$1]) == .orderedAscending
        }
        var ranks = [Int](repeating: 0, count: labels.count)
        for (previous, next) in zip(sorted, sorted.dropFirst()) {
            let tied = labels[previous].localizedStandardCompare(labels[next]) == .orderedSame
            ranks[next] = ranks[previous] + (tied ? 0 : 1)
        }
        for i in rows.indices { rows[i] = ranks[rows[i]] }
        return rows
    }

    /// Stable passes from the last key to the first keep ties in file order.
    /// The worker owns its buffer facade and shares only immutable line storage.
    nonisolated private static func sorted(_ lines: TextLines, _ records: Delimited.Records,
                                           _ base: Int, _ keys: [GridSort]) throws -> [Int] {
        let buffer = TextBuffer()
        buffer.lines = lines
        let range = base..<records.count
        var result = Array(range)
        for key in keys.reversed() {
            var numeric = true
            let values = try range.map { row -> (String, Double?) in
                if row & 511 == 0 { try Task.checkCancellation() }
                let text = records.value(row, key.column, in: buffer)
                let number = numeric ? Self.number(text) : nil
                if !text.isEmpty && number?.isNaN != false { numeric = false }
                return (text, number)
            }
            let ranks = numeric ? nil : try textRanks(values)
            var comparisons = 0
            try result.sort { lhs, rhs in
                comparisons += 1
                if comparisons & 1023 == 0 { try Task.checkCancellation() }
                let i = (key.ascending ? lhs : rhs) - base, j = (key.ascending ? rhs : lhs) - base
                if let ranks { return ranks[i] < ranks[j] }
                let a = values[i], b = values[j]
                if numeric { return (a.1 ?? -.infinity) < (b.1 ?? -.infinity) }
                return a.0.localizedStandardCompare(b.0) == .orderedAscending
            }
        }
        return result
    }

    private var smallSort: Bool {
        guard lines.count <= 512, last * sortOrder.count <= 1024 else { return false }
        var budget = 65536 / max(1, sortOrder.count)
        for i in lines.indices {
            budget -= lines.length(i)
            if budget < 0 { return false }
        }
        return true
    }

    private func rebuild(keepingSelection: Bool = false) {
        cancelSort()
        Trace.mark("table rebuild")
        let base = firstRow, keys = sortOrder
        if keys.isEmpty || last <= base {
            display(last > base ? Array(base..<last) : [], keepingSelection: keepingSelection)
        } else if smallSort {
            if let result = try? Self.sorted(lines, records, base, keys) {
                display(result, keepingSelection: keepingSelection)
            }
        } else {
            // Keep the live permutation interactive unless the records themselves changed.
            if keepingSelection { canvas.redraw() }
            else { display(Array(base..<last), keepingSelection: false) }
            let version = editor.buffer.edits
            let job = Task.detached(priority: .userInitiated) { [lines, records] in
                try? Sheet.sorted(lines, records, base, keys)
            }
            sortJob = job
            DispatchQueue.main.asyncAfter(deadline: .now() + GridSort.indicatorDelay) { [weak self] in
                guard let self, sortJob == job else { return }
                Trace.mark("table sort indicator")
                onSortBusy?(true)
            }
            Task { [weak self] in
                guard let result = await job.value, let self, sortJob == job else { return }
                finishSort(job, result, version)
            }
        }
    }

    private func finishSort(_ job: Task<[Int]?, Never>, _ result: [Int], _ version: Int) {
        guard sortJob == job else { return }
        if canvas.editingCell != nil {
            canvas.afterEditing = { [weak self] in self?.finishSort(job, result, version) }
            return
        }
        sortJob = nil
        onSortBusy?(false)
        guard showsCurrentBuffer else { return }
        if version != editor.buffer.edits { rebuild(keepingSelection: true); return }
        display(result, keepingSelection: true)
    }

    private func display(_ result: [Int], keepingSelection: Bool) {
        let old = order
        order = result
        if keepingSelection, !old.isEmpty { followSelection(from: old) }
        head = clamp(head); anchor = clamp(anchor)
        Trace.mark("table \(order.count) rows, \(sortOrder.count) sort keys")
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
        let rows = chosen.rows, cols = chosenColumns
        s += String(localized: .statusSelection(String(localized: .statusCells(rows.count, cols.count))))
        guard rows.count * cols.count <= Self.summed, let first = cols.first, let last = cols.last else { return s }
        var sum = 0.0, count = 0
        for r in rows {
            let l = raw(row: r)
            var numeric = true
            format.forEachField(l, columns: first...last) { column, range in
                guard numeric, !hidden.contains(column) else { return }
                let text = format.read(l[range])
                if text.isEmpty { return }
                guard let n = Self.number(text) else { numeric = false; return }
                sum += n; count += 1
            }
            if !numeric { return s }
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


    /// The text changed by other hands — typed in, undone, reloaded from disk.
    func changed() {
        guard !applying, canvas.editingCell == nil else { return }   // (a cell being typed in is not to be reloaded from under the typing)
        reloadRecords()
    }

    private func reloadRecords() {
        records = Delimited.Records(lines, format)
        columnsFromText()
        rebuild()
    }

    func step(back: Bool) {
        endEditing(commit: false)
        batch {
            if back { editor.undo(nil) } else { editor.redo(nil) }
        }
        reloadRecords()
    }

    func applySort(_ order: [GridSort]) {
        endEditing(commit: true)
        let resize = sortOrder.count > 1 || order.count > 1
        sortOrder = order
        if resize { canvas.columnsChanged(draw: false) }
        rebuild(keepingSelection: true)
    }

    func focus() { canvas.window?.makeFirstResponder(canvas) }

    // MARK: Editing a cell

    private func batch(_ changes: () -> Void) {
        applying = true
        editor.batchChanges(changes)
        applying = false
    }

    private func asOneStep(_ changes: () -> Void) {
        batch { editor.asOneStep(changes) }
    }

    /// One edit per contiguous run in the file, even for an entire column.
    /// Work backwards so replacing multiline values can't move the next run.
    func fillSelection(with value: String) {
        guard writable, let written = format.written(value) else { NSSound.beep(); return }
        let (rows, cols) = chosen
        let replacement = Array(written.utf16)
        let runs = IndexSet(order[rows]).rangeView
        let extendTo = value.isEmpty ? 0 : cols.last { !hidden.contains($0) } ?? 0
        var reindex = replacement.contains(10)
        asOneStep {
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
        canvas.redraw()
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
        guard !applying else { return }
        canvas.redraw()
        onCursor?()
    }

    /// Every change of the text this table makes: while it is under way the table does not take it for another's.
    private func write(_ a: Pos, _ b: Pos, with text: String, columnEdit: ColumnEdit? = nil) {
        guard writable else { NSSound.beep(); return }
        let wasApplying = applying
        applying = true
        editor.replace(a, b, with: text, columnEdit: columnEdit)
        applying = wasApplying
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
        guard !applying, canvas.editingCell == nil, let record = records.containing(pos.line), let row = order.firstIndex(of: record) else { return }
        let cells = format.split(raw(record: record)), at = offset(of: pos, in: record)
        let column = cells.firstIndex { at <= $0.upperBound } ?? max(0, cells.count - 1)
        if reveal, hidden.remove(column) != nil { canvas.columnsChanged() }
        if reveal || Cell(row: row, column: column) != head || anchor != head { select(Cell(row: row, column: column)) }
    }

    // MARK: Format

    var warning: String? { records.complete ? nil : String(localized: .sheetUnclosed) }
    var writable: Bool { records.complete && !editor.readOnly }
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

    func addHeaderItems(to menu: NSMenu) {
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: .sheetFormat), action: nil, keyEquivalent: "").submenu = formatMenu(includeHeader: false)
        let header = menu.addItem(withTitle: String(localized: .sheetFirstRowIsHeader), action: #selector(menuHeader(_:)), keyEquivalent: "")
        header.target = self
        header.state = hasHeader ? .on : .off
    }

    @objc private func menuHeader(_ item: NSMenuItem) { setHeader(!hasHeader) }

    /// Whether the first line names the columns. Kept with the editor: the table is made anew when its tab comes back.
    func setHeader(_ on: Bool) {
        guard on != hasHeader else { return }
        endEditing(commit: true)
        editor.sheetHasHeader = on
        columnsFromText()
        rebuild()
    }

    /// Travel with the text edit, even if the table is recreated between undo and redo.
    /// Save only the column being removed. Later changes to other columns stay in effect.
    final class ColumnEdit {
        let format: Delimited, index: Int, delta: Int
        var width: Int?, font: AtlasKey?, key: (Int, GridSort)?
        var hidden = false

        init(_ format: Delimited, _ index: Int, _ delta: Int) {
            self.format = format; self.index = index; self.delta = delta
        }
    }

    func shift(_ edit: ColumnEdit, undo: Bool) {
        guard edit.format == format, showsCurrentBuffer else { return }
        let k = edit.index, delta = undo ? -edit.delta : edit.delta
        if delta < 0 {
            edit.width = canvas.resized[k]
            edit.font = canvas.atlas.key
            edit.hidden = hidden.contains(k)
            edit.key = sortOrder.firstIndex { $0.column == k }.map { ($0, sortOrder[$0]) }
        }
        canvas.shiftColumns(at: k, by: delta, sortOrder: &sortOrder)
        if delta > 0 {
            if edit.font == canvas.atlas.key { canvas.resized[k] = edit.width }
            if edit.hidden { hidden.insert(k) }
            if let (priority, key) = edit.key { sortOrder.insert(key, at: min(priority, sortOrder.count)) }
        }
    }

    /// An empty column before the k-th — a separator more in every line. One change of the text, one step to undo.
    func insertColumn(at k: Int) {
        guard writable else { NSSound.beep(); return }
        rewrite(at: k, by: 1) { cells in cells.insert([], at: min(k, cells.count)) }
        columnsFromText()
        rebuild()
        select(Cell(row: head.row, column: k))
    }

    /// The k-th cell of every line, and its separator, gone.
    func deleteColumn(_ k: Int) {
        guard columns > 1, k < columns else { NSSound.beep(); return }
        guard writable else { NSSound.beep(); return }
        rewrite(at: k, by: -1) { cells in if k < cells.count, cells.count > 1 { cells.remove(at: k) } else if k < cells.count { cells[k] = [] } }
        columnsFromText()
        rebuild()
        select(Cell(row: head.row, column: min(k, columns - 1)))
    }

    /// Every line's cells through `change`, written back as one edit. (An empty line stays empty.)
    private func rewrite(at k: Int, by delta: Int, _ change: (inout [[UInt16]]) -> Void) {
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
        let edit = ColumnEdit(format, k, delta)
        write(Pos(0, 0), end(last - 1), with: String(decoding: text, as: UTF16.self), columnEdit: edit)
        shift(edit, undo: false)
        records = Delimited.Records(lines, format)
    }

    // MARK: Rows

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

    private func text(line: Int) -> String { String(decoding: raw(record: line), as: UTF16.self) }

    /// Duplicate Line, of rows: a copy of each chosen row under it in the file; the cursor goes to the last copy.
    func duplicate() {
        guard !order.isEmpty, writable else { NSSound.beep(); return }
        endEditing(commit: true)
        let chosenLines = chosen.rows.map { order[$0] }.sorted(by: >), column = head.column
        asOneStep {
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
        guard !order.isEmpty, writable, sortOrder.isEmpty else { NSSound.beep(); return }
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
        asOneStep {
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
        let rows = chosen.rows, cols = chosenColumns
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
        let destinations = (from.column..<columns).filter { !hidden.contains($0) }
        let source = TextBuffer(string: text), rows = Delimited.Records(source.lines, .clipboard)
        func visit(_ accept: (Int, Int, String) -> Bool) -> Bool {
            for i in 0..<min(rows.count, order.count - from.row) {
                let last = rows.line(i + 1) - 1
                let l = source.text(Pos(rows.line(i), 0), Pos(last, source.lines.length(last)))
                let cells = Delimited.clipboard.split(l)
                for k in 0..<min(cells.count, destinations.count) {
                    if !accept(from.row + i, destinations[k], Delimited.clipboard.read(l[cells[k]])) { return false }
                }
            }
            return true
        }
        if format.quote == nil, !visit({ format.written($2) != nil }) { NSSound.beep(); return }
        asOneStep { _ = visit { set(row: $0, column: $1, to: $2); return true } }
        canvas.redraw()
        onCursor?()
    }

    /// Debug: the size, the order, the cursor, the first rows.
    var summary: String {
        let rows = order.prefix(4).map { line in "\(self.line(of: line) + 1): " + (0..<columns).map { value(line: line, column: $0) }.joined(separator: " · ") }
        let names = titles.joined(separator: " · ").replacingOccurrences(of: "\n", with: "↵")
        let keys = sortOrder.map { "\($0.column)\($0.ascending ? "↑" : "↓")" }.joined(separator: ",")
        return "\(order.count) rows, \(columns) columns [\(names)]" + (keys.isEmpty ? "" : " by " + keys)
            + (sorting ? " sorting" : "") + (hasHeader ? "" : " no header") + (hidden.isEmpty ? "" : " hidden \(hidden.sorted().map { $0 + 1 })")
            + " at \(head.row + 1):\(head.column + 1)" + (anchor != head ? " from \(anchor.row + 1):\(anchor.column + 1)" : "") + " top \(canvas.topRow + 1) | " + rows.joined(separator: " | ").replacingOccurrences(of: "\n", with: "↵")
    }
}

extension Sheet: GridRowEditing, GridColumnEditing {
    var hiddenColumns: Set<Int> {
        get { hidden }
        set { hidden = newValue }
    }

    var rowCount: Int { order.count }
    func number(_ row: Int) -> Int { line(of: order[row]) + 1 }
    var canRenameColumns: Bool { hasHeader }
    func value(at cell: GridCell) -> String { value(line: order[cell.row], column: cell.column) }
    func insertRow(below: Bool) { add(below: below) }

    func cells(row: Int, columns: ClosedRange<Int>, draw: (Int, Delimited.Field, GridContent, [Range<Int>]) -> Void) {
        let l = raw(row: row), record = order[row]
        let found = editor.matches
        var mi = found.isEmpty ? 0 : editor.matchIndex(atOrAfter: Pos(line(of: record), 0))
        let endLine = line(of: record + 1)
        format.forEachField(l, columns: columns) { c, range in
            guard !hidden.contains(c), !range.isEmpty else { return }
            let cell = l[range], value = format.field(cell)
            var hits = [Range<Int>]()
            while mi < found.count, found[mi].line < endLine {
                let m = found[mi], base = offset(of: Pos(m.line, 0), in: record)
                if base + m.start > range.upperBound { break }
                mi += 1
                guard base + m.start >= range.lowerBound else { continue }
                let a = format.shown(cell, base + m.start - range.lowerBound)
                let b = format.shown(cell, min(base + m.end, range.upperBound) - range.lowerBound)
                hits.append(displayWidth(value.prefix(a))..<displayWidth(value.prefix(max(a, b))))
            }
            draw(c, value, .plain, hits)
        }
    }
}
