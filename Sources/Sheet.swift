import AppKit

/// CSV and TSV: what separates the cells, and a cell as written against a cell as read.
enum Delimited {
    /// The comma, semicolon or tab that separates the cells of a file by that name; nil — not such a file.
    /// A .csv is read by whichever of the three its first line has most of: "CSV" from a spreadsheet is often semicolons.
    static func separator(for url: URL?, first line: [UInt16]) -> UInt16? {
        switch url?.pathExtension.lowercased() {
        case "tsv", "tab": return 9
        case "csv":
            let counts = [44, 59, 9].map { c in (c, line.reduce(0) { $0 + ($1 == c ? 1 : 0) }) }
            return counts.max { $0.1 < $1.1 }.map { $0.1 > 0 ? UInt16($0.0) : 44 }
        default: return nil
        }
    }

    /// The cells of a row, without the separators between them. A separator inside "quotes" is part of its cell.
    static func split(_ l: [UInt16], _ separator: UInt16) -> [Range<Int>] {
        var out = [Range<Int>](), from = 0, quoted = false
        for (i, c) in l.enumerated() {
            if c == 34 { quoted.toggle() } else if c == separator && !quoted { out.append(from..<i); from = i + 1 }
        }
        out.append(from..<l.count)
        return out
    }

    /// A cell as it reads: without the quotes round it, "" for a quote.
    static func read(_ cell: ArraySlice<UInt16>) -> String {
        let text = String(decoding: cell, as: UTF16.self)
        guard text.count >= 2, text.hasPrefix("\""), text.hasSuffix("\"") else { return text }
        return String(text.dropFirst().dropLast()).replacingOccurrences(of: "\"\"", with: "\"")
    }

    /// Where in the cell as it reads a place of the cell as it is written falls: the quotes round it and the doubled ones do not count.
    static func shown(_ cell: ArraySlice<UInt16>, _ offset: Int) -> Int {
        guard cell.count >= 2, cell.first == 34, cell.last == 34 else { return min(max(offset, 0), cell.count) }
        var n = 0, i = cell.startIndex + 1
        let stop = min(cell.startIndex + offset, cell.endIndex - 1)
        while i < stop {
            i += cell[i] == 34 && i + 1 < cell.endIndex - 1 && cell[i + 1] == 34 ? 2 : 1
            n += 1
        }
        return n
    }

    /// A value as it is written in a cell: in quotes when it holds the separator, a quote, or space at its ends.
    static func written(_ value: String, _ separator: UInt16) -> String {
        let value = value.replacingOccurrences(of: "\n", with: " ")   // a row is a line here
        let mark = String(decoding: [separator], as: UTF16.self)
        guard value.contains(mark) || value.contains("\"") || value != value.trimmingCharacters(in: .whitespaces) else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

/// A CSV or TSV file as a table, in place of its text — a grid of our own, as IDEA's data editor is: the editor's
/// font, a cell cursor moved by the arrows, a range chosen with Shift or the mouse, a cell edited where it stands,
/// a click on a column's name to sort by it. It is drawn by the editor's Metal renderer (`SheetCanvas`): the same
/// atlas of glyphs, the same pass.
/// The text stays what the file is: a row is a line of the editor's buffer, read as it is shown, and a cell changed
/// is that piece of the line changed through the editor — its undo, its unsaved mark, its saving. The first line
/// names the columns. Sorting is of the view: it moves no line in the file.
@MainActor final class Sheet: NSObject, NSTextFieldDelegate {
    struct Cell: Equatable { var row: Int, column: Int }

    let editor: EditorView
    let separator: UInt16
    let canvas = SheetCanvas()
    var view: NSView { canvas }

    private(set) var order = [Int]()                                  // a row of the table → its line in the file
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
    /// The lines that are rows: all after the first, but for the empty one a final newline leaves.
    private var last: Int {
        let n = lines.count
        return n > 1 && lines[n - 1].isEmpty ? n - 1 : n
    }
    var lineCount: Int { lines.count }

    init(editor: EditorView, separator: UInt16) {
        self.editor = editor
        self.separator = separator
        super.init()
        canvas.sheet = self
        editor.focusProxy = canvas
        editor.onMatchesShown = { [weak self] in self?.canvas.redraw() }
        columnsFromText()
        rebuild()
    }

    // MARK: Columns and rows

    /// A column for each cell of the widest of the first rows, as wide as the longest of what those rows hold.
    private func columnsFromText() {
        Trace.mark("table columns")
        // The first rows, and as many again from all down the file: a long file's later rows are wider (its numbers grow).
        let head = min(last, 300), step = max(1, (last - head) / 300)
        let sample = Array(0..<head) + Array(stride(from: head, to: last, by: step))
        let count = max(1, sample.prefix(head).map { Delimited.split(lines[$0], separator).count }.max() ?? 1)
        measure = [Int](repeating: 3, count: count)
        titles = [String](repeating: "", count: count)
        for line in sample {
            let l = lines[line]
            for (k, r) in Delimited.split(l, separator).enumerated() where k < count {
                let text = Delimited.read(l[r])
                if line == 0 && hasHeader { titles[k] = text }
                measure[k] = max(measure[k], displayWidth(text.utf16) + (line == 0 && hasHeader ? 2 : 0))   // (the header's arrow wants room too)
            }
        }
        if !hasHeader { titles = (1...count).map { "C\($0)" }; measure = zip(measure, titles).map { max($0, $1.count + 2) } }
        hidden = hidden.filter { $0 < count }
        if hidden.count >= count { hidden.removeAll() }
        canvas.columnsChanged()
    }

    func value(line: Int, column: Int) -> String {
        let l = lines[line], cells = Delimited.split(l, separator)
        return column < cells.count ? Delimited.read(l[cells[column]]) : ""
    }

    func raw(row: Int) -> [UInt16] { lines[order[row]] }

    func values(row: Int) -> [String] {
        let l = lines[order[row]]
        return Delimited.split(l, separator).map { Delimited.read(l[$0]) }
    }

    /// The rows in the order asked for: by a column's values — as numbers when they all are — or as the file has them.
    private func rebuild() {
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
        head = clamp(head); anchor = clamp(anchor)
        Trace.mark("table \(order.count) rows" + (sorted.map { ", sorted by \($0.column)" } ?? ""))
        canvas.redraw()
        onCursor?()
    }

    /// The cursor or the choice moved, or what is chosen changed: the status bar's position (`positionStatus`).
    var onCursor: (() -> Void)?

    /// The cursor as the status bar says it — its line in the file and its column — then what is chosen: how many
    /// cells, and when they are numbers, what they add up to. (Up to `summed` cells: this comes on every move.)
    var positionStatus: String {
        guard !order.isEmpty else { return "" }
        var s = "\(order[head.row] + 1):\(head.column + 1)"
        guard anchor != head else { return s }
        let (rows, cols) = chosen
        s += String(localized: .statusSelection(String(localized: .statusCells(rows.count, cols.count))))
        guard rows.count * cols.count <= Self.summed else { return s }
        var sum = 0.0, count = 0
        for r in rows {
            let l = lines[order[r]], cells = Delimited.split(l, separator)
            for c in cols where c < cells.count {
                let text = Delimited.read(l[cells[c]])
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
        guard let row = order.firstIndex(of: line - 1) else { NSSound.beep(); return }
        select(Cell(row: row, column: column - 1))
    }

    private func clamp(_ c: Cell) -> Cell { Cell(row: min(max(c.row, 0), max(0, order.count - 1)), column: min(max(c.column, 0), max(0, columns - 1))) }

    /// The text changed by other hands — typed in, undone, reloaded from disk.
    func changed() {
        guard !applying, field == nil else { return }   // (a cell being typed in is not to be reloaded from under the typing)
        columnsFromText()
        rebuild()
    }

    func step(back: Bool) {
        endEditing(commit: false)
        if back { editor.undo(nil) } else { editor.redo(nil) }
        columnsFromText()
        rebuild()
    }

    /// A click on a column's name, as in IDEA: by that column, then the other way, then as the file has them.
    func sort(column: Int) {
        endEditing(commit: true)
        if sorted?.column != column { sorted = (column, true) } else if sorted?.ascending == true { sorted = (column, false) } else { sorted = nil }
        rebuild()
    }

    func sort(column: Int, ascending: Bool) {
        endEditing(commit: true)
        sorted = (column, ascending)
        rebuild()
    }

    func unsorted() {
        guard sorted != nil else { return }
        sorted = nil
        rebuild()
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
        guard !order.isEmpty, !editor.readOnly else { NSSound.beep(); return }
        select(c)
        open(head, text: typed ?? value(line: order[head.row], column: head.column), caretAtEnd: typed != nil)
    }

    /// The same field over a column's name (row -1): the first line's cell, changed as any other is.
    func rename(column: Int) {
        guard hasHeader, !editor.readOnly, column < columns, !hidden.contains(column) else { NSSound.beep(); return }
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
        else if commit { set(row: cell.row, column: cell.column, to: text) }
        if had { focus() }
        canvas.redraw()
    }

    /// The cell's piece of its line becomes the value as it is written; a row too short for that column gets the separators up to it.
    func set(row: Int, column: Int, to value: String) {
        guard row < order.count else { return }
        put(line: order[row], column: column, value: value)
    }

    func retitle(column: Int, to name: String) {
        guard hasHeader, column < columns else { return }
        put(line: 0, column: column, value: name)
        columnsFromText()
    }

    private func put(line: Int, column: Int, value: String) {
        guard value != self.value(line: line, column: column) else { return }
        let l = lines[line], cells = Delimited.split(l, separator), text = Delimited.written(value, separator)
        if column < cells.count {
            write(Pos(line, cells[column].lowerBound), Pos(line, cells[column].upperBound), with: text)
        } else {
            write(Pos(line, l.count), Pos(line, l.count), with: String(repeating: String(decoding: [separator], as: UTF16.self), count: column - cells.count + 1) + text)
        }
        canvas.redraw()
        onCursor?()
    }

    /// Every change of the text this table makes: while it is under way the table does not take it for another's.
    private func write(_ a: Pos, _ b: Pos, with text: String) {
        applying = true
        editor.replace(a, b, with: text)
        applying = false
    }

    /// The editor's caret went somewhere — Find's next match, an undo: the cursor goes to the cell that is there.
    func follow(_ pos: Pos) {
        guard !applying, field == nil, pos.line < lines.count, let row = order.firstIndex(of: pos.line) else { return }
        let cells = Delimited.split(lines[pos.line], separator)
        let column = cells.firstIndex { pos.col <= $0.upperBound } ?? max(0, cells.count - 1)
        if Cell(row: row, column: column) != head || anchor != head { select(Cell(row: row, column: column)) }
    }

    /// Delete: the chosen cells are emptied; the rows stay.
    func clear() {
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
            let writable = !editor.readOnly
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
        guard !editor.readOnly, last > 0 else { NSSound.beep(); return }
        endEditing(commit: true)
        var text = [UInt16]()
        for line in 0..<last {
            if line > 0 { text.append(10) }
            let l = lines[line]
            if l.isEmpty { continue }
            var cells = Delimited.split(l, separator).map { Array(l[$0]) }
            change(&cells)
            for (i, cell) in cells.enumerated() {
                if i > 0 { text.append(separator) }
                text.append(contentsOf: cell)
            }
        }
        write(Pos(0, 0), Pos(last - 1, lines[last - 1].count), with: String(decoding: text, as: UTF16.self))
    }

    @objc private func addAbove() { add(below: false) }
    @objc private func addBelow() { add(below: true) }

    /// An empty row — a line of separators — beside the cursor's in the file; with no rows, at the end.
    func add(below: Bool, row chosen: Int? = nil) {
        endEditing(commit: true)
        let row = order.isEmpty ? -1 : (chosen ?? head.row)
        let line = row >= 0 && row < order.count ? order[row] : last - 1
        let empty = String(repeating: String(decoding: [separator], as: UTF16.self), count: max(0, columns - 1))
        if below || row < 0 { write(Pos(line, lines[line].count), Pos(line, lines[line].count), with: "\n" + empty) }
        else { write(Pos(line, 0), Pos(line, 0), with: empty + "\n") }
        let new = below || row < 0 ? line + 1 : line
        rebuild()
        if let at = order.firstIndex(of: new) { select(Cell(row: at, column: head.column)) }
    }

    @objc private func deleteRows() { delete(rows: IndexSet(integersIn: chosen.rows)) }
    /// Rows chosen whole, by their numbers: Delete then is of the rows, not of what their cells hold.
    private(set) var rowsChosen = false

    /// From the keys: the chosen rows go — once it is said that they are to.
    func deleteChosen() {
        guard !order.isEmpty, !editor.readOnly, canvas.window != nil else { NSSound.beep(); return }
        endEditing(commit: true)
        let rows = IndexSet(integersIn: chosen.rows)
        canvas.reveal(head)
        Popup.Question.ask(String(localized: .sheetDeleteRowsQuestion(rows.count)), confirm: String(localized: .actionDelete), destructive: true,
                           under: canvas.band(rows: chosen.rows), of: canvas) { [weak self] in self?.delete(rows: rows) }
    }

    private func text(line: Int) -> String { String(decoding: lines[line], as: UTF16.self) }

    /// Duplicate Line, of rows: a copy of each chosen row under it in the file; the cursor goes to the last copy.
    func duplicate() {
        guard !order.isEmpty, !editor.readOnly else { NSSound.beep(); return }
        endEditing(commit: true)
        let chosenLines = chosen.rows.map { order[$0] }.sorted(by: >), column = head.column
        for line in chosenLines { write(Pos(line, lines[line].count), Pos(line, lines[line].count), with: "\n" + text(line: line)) }
        columnsFromText()
        rebuild()
        // (each copy pushed the lines below it one down: the lowest chosen line's copy is that many further)
        if let low = chosenLines.first, let at = order.firstIndex(of: low + chosenLines.count) { select(Cell(row: at, column: column)) }
    }

    /// Move Line Up and Down, of rows: the chosen rows change places with the one above or below them in the file.
    /// Sorted, the table is not in the file's order, and there is no "above" to move to.
    func moveRows(_ d: Int) {
        let rows = chosen.rows
        guard !order.isEmpty, !editor.readOnly, sorted == nil else { NSSound.beep(); return }
        endEditing(commit: true)
        let first = order[rows.lowerBound], end = order[rows.upperBound]
        let block = (first...end).map { text(line: $0) }.joined(separator: "\n")
        if d < 0 {
            guard first > firstRow else { return }   // (line 0 names the columns)
            write(Pos(first - 1, 0), Pos(end, lines[end].count), with: block + "\n" + text(line: first - 1))
        } else {
            guard end + 1 < last else { return }
            write(Pos(first, 0), Pos(end + 1, lines[end + 1].count), with: text(line: end + 1) + "\n" + block)
        }
        let a = anchor, h = head
        rebuild()
        anchor = clamp(Cell(row: a.row + d, column: a.column))
        head = clamp(Cell(row: h.row + d, column: h.column))
        canvas.reveal(head)
        canvas.redraw()
        onCursor?()
    }

    func delete(rows: IndexSet) {
        endEditing(commit: false)
        for line in rows.filter({ $0 < order.count }).map({ order[$0] }).sorted(by: >) {
            if line + 1 < lines.count { write(Pos(line, 0), Pos(line + 1, 0), with: "") }
            else { write(Pos(line - 1, lines[line - 1].count), Pos(line, lines[line].count), with: "") }
        }
        rebuild()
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
        return rows.filter { $0 < order.count }.map { r in cols.map { value(line: order[r], column: $0) }.joined(separator: "\t") }.joined(separator: "\n")
    }

    /// From the cursor right and down: a line a row, a tab a cell. What would fall past the last row is left out.
    func paste() {
        if let text = NSPasteboard.general.string(forType: .string) { paste(text) }
    }

    func paste(_ text: String) {
        guard !order.isEmpty else { return }
        let from = Cell(row: chosen.rows.lowerBound, column: chosen.columns.lowerBound)
        editor.asOneStep {
            for (i, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() where from.row + i < order.count {
                for (k, cell) in line.split(separator: "\t", omittingEmptySubsequences: false).enumerated() where from.column + k < columns {
                    set(row: from.row + i, column: from.column + k, to: String(cell))
                }
            }
        }
    }

    /// Debug: the size, the order, the cursor, the first rows.
    var summary: String {
        let rows = order.prefix(4).map { line in "\(line + 1): " + (0..<columns).map { value(line: line, column: $0) }.joined(separator: " · ") }
        return "\(order.count) rows, \(columns) columns [\(titles.joined(separator: " · "))]" + (sorted.map { " by \($0.column)\($0.ascending ? "↑" : "↓")" } ?? "")
            + (hasHeader ? "" : " no header") + (hidden.isEmpty ? "" : " hidden \(hidden.sorted().map { $0 + 1 })")
            + " at \(head.row + 1):\(head.column + 1)" + (anchor != head ? " from \(anchor.row + 1):\(anchor.column + 1)" : "") + " top \(canvas.topRow + 1) | " + rows.joined(separator: " | ")
    }
}

/// The table on screen: a Metal layer of its own, filled by the editor's renderer — rectangles and the glyphs of the
/// shared atlas, in one pass. Everything is in pixels, as in the editor. The cells scroll under the columns' names
/// and beside the rows' numbers; only what is in sight is laid out, however many rows the file has.
@MainActor final class SheetCanvas: MetalCanvas {
    weak var sheet: Sheet?
    private var scrollX = 0, scrollY = 0
    private var widths = [Int](), edges = [0]     // each column's width, and where each begins (and the last ends)
    private var resized = [Int: Int]()            // the columns dragged to a width of their own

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
            cells.append((c == 9 ? 32 : c, pair ? units[i + 1] : 0, wide ? 2 : 1))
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
                let l = s.raw(row: r), cells = Delimited.split(l, s.separator), y = y0 + r * rowH, line = s.order[r]
                // What Find found, as in the text: a wash under the piece of the cell that matches.
                var mi = s.editor.matchIndex(atOrAfter: Pos(line, 0))
                while mi < found.count, found[mi].line == line {
                    let m = found[mi]
                    mi += 1
                    guard let c = cells.firstIndex(where: { m.start >= $0.lowerBound && m.start <= $0.upperBound }), c >= firstColumn, c <= lastColumn, widths[c] > 0 else { continue }
                    let cell = l[cells[c]], shown = Array(Delimited.read(cell).utf16)
                    let a = Delimited.shown(cell, m.start - cells[c].lowerBound), b = Delimited.shown(cell, min(m.end, cells[c].upperBound) - cells[c].lowerBound)
                    let from = displayWidth(shown.prefix(a)) * cw, to = displayWidth(shown.prefix(max(a, b))) * cw, room = widths[c] - 2 * pad
                    rect(x0 + edges[c] + pad + min(from, room), y + (rowH - ch) / 2, min(to, room) - min(from, room), ch, theme.searchMatch)
                }
                for c in firstColumn...lastColumn where c < cells.count && !cells[c].isEmpty && widths[c] > 0 && s.editingCell != Sheet.Cell(row: r, column: c) {
                    text(Delimited.read(l[cells[c]]), x0 + edges[c], y, width: widths[c], theme.fg)
                }
                rect(g, y + rowH - hair, min(viewW, x0 + contentW) - g, hair, rule)
            }
            let bottom = min(viewH, y0 + rows * rowH)
            for c in firstColumn...lastColumn where widths[c] > 0 { rect(x0 + edges[c + 1] - hair, h, hair, bottom - h, rule) }
            // The cursor: the one cell the keys act on.
            let cx = x0 + edges[s.head.column], cy = y0 + s.head.row * rowH, cwidth = widths[s.head.column], t = max(2, Int(scale))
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
                text(String(s.order[r] + 1), 0, y0 + r * rowH, width: g, tinted(theme.fg, on ? 0xC8 : 0x66), right: true)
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
        let p = convert(event.locationInWindow, from: nil)
        switch barUnder(event) {   // the bars lie over the cells: a press there is theirs
        case 1: if let thumb = thumbDown { s.endEditing(commit: true); barDown.take(pointer: Int(p.y * scale), thumb: thumb); dragBars(event) }; return
        case 2: if let thumb = thumbAcross { s.endEditing(commit: true); barAcross.take(pointer: Int(p.x * scale), thumb: thumb); dragBars(event) }; return
        default: break
        }
        switch place(event) {
        case .cell(let c):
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
        let inX = min(max(Int(p.x * scale) - gutterW + scrollX, 0), max(0, contentW - 1))
        let column = edges.lastIndex { $0 <= inX }.map { min($0, widths.count - 1) } ?? 0
        s.select(Sheet.Cell(row: row, column: column), extending: true)
    }

    override func mouseUp(with event: NSEvent) {
        if dragging != nil { window?.invalidateCursorRects(for: self) }
        if barDown.grab != nil || barAcross.grab != nil { barDown.grab = nil; barAcross.grab = nil; redraw() }
        dragging = nil
        numbersFrom = nil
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
