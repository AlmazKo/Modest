import AppKit

struct GridCell: Equatable {
    var row: Int, column: Int
}

struct GridSelection {
    var head = GridCell(row: 0, column: 0), anchor = GridCell(row: 0, column: 0)
    var rowsChosen = false
}

struct GridSort: Equatable, Sendable {
    static let indicatorDelay = DispatchTimeInterval.milliseconds(150)
    let column: Int
    var ascending = true
    fileprivate static let digits = Array("⁰¹²³⁴⁵⁶⁷⁸⁹")
}

extension Array where Element == GridSort {
    /// A plain click starts over when several keys are active. Shift cycles just one key.
    mutating func cycle(column: Int, extending: Bool) {
        if !extending, count > 1 { removeAll() }
        if let i = firstIndex(where: { $0.column == column }) {
            if self[i].ascending { self[i].ascending = false } else { remove(at: i) }
        } else {
            if !extending { removeAll() }
            append(GridSort(column: column))
        }
    }

    func mark(column: Int) -> String {
        guard let i = firstIndex(where: { $0.column == column }) else { return "" }
        var mark = self[i].ascending ? " ↑" : " ↓"
        if count > 1 {
            for digit in String(i + 1) { if let n = digit.wholeNumberValue { mark.append(GridSort.digits[n]) } }
        }
        return mark
    }
}

/// A virtual row space shared by paged sources. Only visible pages and one
/// neighbour on either side hold rows or have a read in flight.
struct GridPages<Row> {
    var size = 256
    var rows = 0
    var count: Int { rows == 0 ? 0 : (rows - 1) / size + 1 }
    private(set) var cached = [Int: [Row]]()
    private var reads = [Range<Int>: Task<Void, Never>]()
    private var wanted = 0..<0
    var loading: Bool { !reads.isEmpty }

    subscript(row: Int) -> Row? {
        guard let page = cached[row / size], page.indices.contains(row % size) else { return nil }
        return page[row % size]
    }

    mutating func clear() {
        for read in reads.values { read.cancel() }
        reads.removeAll()
        cached.removeAll()
        wanted = 0..<0
        rows = 0
    }

    mutating func store(_ page: [Row], at index: Int) {
        cached[index] = page
    }

    /// A scroll can discard part of a pending read. Keep its useful pages and
    /// give each its own storage so evicting a neighbour releases its rows.
    mutating func finish(_ data: [Row], pages: Range<Int>) {
        guard reads.removeValue(forKey: pages) != nil else { return }
        for i in pages.clamped(to: wanted) {
            let offset = (i - pages.lowerBound) * size
            cached[i] = pages.count == 1 ? data : Array(data.dropFirst(offset).prefix(size))
        }
    }

    mutating func prepare(_ visible: ClosedRange<Int>, load: (Range<Int>, Range<Int>) -> Task<Void, Never>) {
        guard rows > 0 else { return }
        wanted = max(0, visible.lowerBound / size - 1)..<min(count, visible.upperBound / size + 2)
        for pages in reads.keys where !pages.overlaps(wanted) { reads.removeValue(forKey: pages)?.cancel() }
        for i in cached.keys where !wanted.contains(i) { cached.removeValue(forKey: i) }

        // A single query per gap avoids repeating the same deep OFFSET and sort.
        func missing(_ i: Int) -> Bool { cached[i] == nil && !reads.keys.contains { $0.contains(i) } }
        var i = wanted.lowerBound
        while i < wanted.upperBound {
            guard missing(i) else { i += 1; continue }
            let first = i
            repeat { i += 1 } while i < wanted.upperBound && missing(i)
            let pages = first..<i
            reads[pages] = load(pages, (first * size)..<min(rows, i * size))
        }
    }
}

enum GridContent: Sendable {
    case plain, null, blob, syntax([UInt8])
}

/// A grid asks for the visible rows only. A paged source schedules reads in prepare
/// and draws from its cache without waiting for disk or the database.
@MainActor protocol GridSource: AnyObject {
    /// A source can stream a field directly from its backing store.
    associatedtype CellText: Sequence<UInt16>
    var canvas: GridCanvas { get }
    var rowCount: Int { get }
    var lineCount: Int { get }
    var titles: [String] { get }
    var measure: [Int] { get }
    var hiddenColumns: Set<Int> { get set }
    var sortOrder: [GridSort] { get }
    func applySort(_ order: [GridSort])
    var selection: GridSelection { get set }
    var onCursor: (() -> Void)? { get }
    func number(_ row: Int) -> Int
    func prepare(_ rows: ClosedRange<Int>)
    func cells(row: Int, columns: ClosedRange<Int>, draw: (Int, CellText, GridContent, [Range<Int>]) -> Void)
    func addHeaderItems(to menu: NSMenu)
    func addRowItems(to menu: NSMenu)
    func openCell(_ cell: GridCell)
    func copy()
}

extension GridSource {
    func addHeaderItems(to menu: NSMenu) {}
    func addRowItems(to menu: NSMenu) {}

    func headerMenu(column: Int?) -> NSMenu {
        let menu = canvas.makeHeaderMenu(column: column)
        addHeaderItems(to: menu)
        return menu
    }

    func rowMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let copy = menu.addItem(withTitle: String(localized: .actionCopy), action: #selector(GridCanvas.copy(_:)), keyEquivalent: "")
        copy.target = canvas
        addRowItems(to: menu)
        canvas.addRowEdits(to: menu)
        return menu
    }

    var columns: Int { titles.count }
    var lineCount: Int { rowCount }
    func number(_ row: Int) -> Int { row + 1 }
    func prepare(_ rows: ClosedRange<Int>) {}
    var head: GridCell {
        get { selection.head }
        set { selection.head = newValue }
    }
    var anchor: GridCell {
        get { selection.anchor }
        set { selection.anchor = newValue }
    }
    var rowsChosen: Bool {
        get { selection.rowsChosen }
        set { selection.rowsChosen = newValue }
    }

    func clamp(_ c: GridCell) -> GridCell { GridCell(row: min(max(c.row, 0), max(0, rowCount - 1)), column: min(max(c.column, 0), max(0, columns - 1))) }

    /// The chosen cells: the rows and columns between the cursor and where the choice began.
    var chosen: (rows: ClosedRange<Int>, columns: ClosedRange<Int>) {
        (min(anchor.row, head.row)...max(anchor.row, head.row), min(anchor.column, head.column)...max(anchor.column, head.column))
    }

    var chosenColumns: [Int] {
        let hidden = hiddenColumns
        return chosen.columns.filter { !hidden.contains($0) }
    }

    func select(_ c: GridCell, extending: Bool = false) {
        guard rowCount > 0 else { return }
        canvas.endEditing(commit: true)
        rowsChosen = false
        head = inSight(clamp(c), from: head.column)
        if !extending { anchor = head }
        canvas.reveal(head)
        canvas.redraw()
        onCursor?()
    }

    func selectRows(_ rows: ClosedRange<Int>) {
        guard rowCount > 0 else { return }
        canvas.endEditing(commit: true)
        anchor = inSight(clamp(GridCell(row: rows.lowerBound, column: 0)), from: 0)
        head = inSight(clamp(GridCell(row: rows.upperBound, column: columns - 1)), from: columns)
        rowsChosen = true
        canvas.redraw()
        onCursor?()
    }

    func selectColumn(_ column: Int) {
        guard rowCount > 0 else { return }
        canvas.endEditing(commit: true)
        anchor = clamp(GridCell(row: 0, column: column))
        head = clamp(GridCell(row: rowCount - 1, column: column))
        rowsChosen = false
        canvas.redraw()
        onCursor?()
    }

    func sort(column: Int, extending: Bool = false) {
        var order = sortOrder
        order.cycle(column: column, extending: extending)
        applySort(order)
    }

    func sort(column: Int, ascending: Bool) {
        applySort([GridSort(column: column, ascending: ascending)])
    }

    func unsorted() {
        if !sortOrder.isEmpty { applySort([]) }
    }

    func hide(column: Int) {
        guard titles.indices.contains(column), columns - hiddenColumns.count > 1, !hiddenColumns.contains(column) else { return }
        canvas.endEditing(commit: true)
        hiddenColumns.insert(column)
        head = inSight(head, from: head.column)
        anchor = head
        rowsChosen = false
        canvas.columnsChanged()
        onCursor?()
    }

    func showAllColumns() {
        hiddenColumns.removeAll()
        canvas.columnsChanged()
        onCursor?()
    }

    /// A hidden column is no place for the cursor: it goes on the way it was going to the next one in sight.
    func inSight(_ c: GridCell, from: Int) -> GridCell {
        guard hiddenColumns.contains(c.column) else { return c }
        let way = c.column >= from ? 1 : -1
        var k = c.column
        while k >= 0, k < columns, hiddenColumns.contains(k) { k += way }
        if k < 0 || k >= columns { k = c.column; while k >= 0, k < columns, hiddenColumns.contains(k) { k -= way } }
        return GridCell(row: c.row, column: min(max(k, 0), max(0, columns - 1)))
    }

    func move(rows: Int, columns by: Int, extending: Bool = false) { select(GridCell(row: head.row + rows, column: head.column + by), extending: extending) }
}

/// The table on screen: a Metal layer of its own, filled by the editor's renderer — rectangles and the glyphs of the
/// shared atlas, in one pass. Everything is in pixels, as in the editor. The cells scroll under the columns' names
/// and beside the rows' numbers; only what is in sight is laid out, however many rows the file has.
@MainActor final class GridCanvas: MetalCanvas {
    var useDataGridColors = false
    weak var source: (any GridSource)?
    var afterEditing: (@MainActor () -> Void)?
    var editSession: (cell: GridCell, field: NSTextField)?
    private var rowEditing: (any GridRowEditing)? { source as? any GridRowEditing }
    private var editing: (any GridEditing)? { source as? any GridEditing }
    var scrollX = 0, scrollY = 0
    private var widths = [Int](), edges = [0]     // each column's width, and where each begins (and the last ends)
    var resized = [Int: Int]()            // the columns dragged to a width of their own

    // MARK: Measures (pixels)

    private var cw: Int { atlas.cellW }
    private var ch: Int { atlas.cellH }
    /// The look every table has (a Markdown page's too): its measures and grounds are not this view's to choose.
    private var look: TableLook { TableLook(scale: scale, cellH: ch, theme: theme) }
    private var pad: Int { look.pad }
    private var rowH: Int { look.rowH }
    private var headH: Int { look.headH }
    private var gutterW: Int { max(3, String(source?.lineCount ?? 0).count) * cw + 2 * pad }
    private var hair: Int { look.hair }
    private var rowCount: Int { source?.rowCount ?? 0 }
    private var contentW: Int { edges.last ?? 0 }
    private var contentH: Int { rowCount * rowH }

    var message: String?
    var topRow: Int { scrollY / max(1, rowH) }

    override func styleChanged(atlasChanged: Bool) {
        if atlasChanged { resized.removeAll(); layoutColumns() }
    }

    override func sizeChanged() { window?.invalidateCursorRects(for: self) }

    /// The sheet has other columns, or other text in them.
    func resetLayout() {
        scrollX = 0
        scrollY = 0
        resized.removeAll()
        dragging = nil
        numbersFrom = nil
        draggingCells = false
        columnsChanged()
    }

    func columnsChanged(draw: Bool = true) {
        guard atlas != nil else { return }
        layoutColumns()
        window?.invalidateCursorRects(for: self)
        if draw { redraw() }
    }

    /// Keep widths, visibility and ordering attached to their original columns.
    func shiftColumns(at k: Int, by delta: Int, sortOrder: inout [GridSort]) {
        func moved(_ column: Int) -> Int? {
            if delta < 0 && column == k { return nil }
            return column >= k ? column + delta : column
        }
        resized = Dictionary(uniqueKeysWithValues: resized.compactMap { column, width in
            moved(column).map { ($0, width) }
        })
        if let source { source.hiddenColumns = Set(source.hiddenColumns.compactMap(moved)) }
        sortOrder = sortOrder.compactMap { key in
            moved(key.column).map { GridSort(column: $0, ascending: key.ascending) }
        }
    }

    private func layoutColumns() {
        let hidden = source?.hiddenColumns ?? []
        var measure = source?.measure ?? []
        if let source, source.sortOrder.count > 1 {
            for (index, key) in source.sortOrder.enumerated() where measure.indices.contains(key.column) {
                let name = displayWidth(source.titles[key.column].utf16)
                measure[key.column] = max(measure[key.column], name + 2 + String(index + 1).count)
            }
        }
        widths = measure.enumerated().map { k, chars in hidden.contains(k) ? 0 : resized[k] ?? min(chars, 48) * cw + 2 * pad }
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

    /// Reused across cells. Keep just the visible glyphs so we can right-align numbers
    /// and replace the last whole glyph with an ellipsis when another one won't fit.
    private var glyphs = [(hi: UInt16, lo: UInt16, width: Int, ink: UInt32)]()

    private func text(_ units: some Sequence<UInt16>, _ x: Int, _ y: Int, width: Int, _ color: UInt32,
                      style: UInt8 = 0, right: Bool = false, kinds: [UInt8]? = nil) {
        let room = (width - 2 * pad) / cw
        guard room > 0 else { return }
        glyphs.removeAll(keepingCapacity: true)
        var iter = units.makeIterator(), used = 0, i = 0
        var next = iter.next()
        while let c = next {
            next = iter.next()
            if c == 0xFE0F { i += 1; continue }
            let lo = next ?? 0
            let pair = c & 0xFC00 == 0xD800 && lo & 0xFC00 == 0xDC00
            let n = pair || isWideUnit(c) ? 2 : 1
            if used + n > room {
                if used == room { used -= glyphs.removeLast().width }
                glyphs.append((0x2026, 0, 1, color))
                used += 1
                break
            }
            let ink = kinds.map { theme.kinds[Int($0[i])] } ?? color
            let hi: UInt16 = !pair && c & 0xF800 == 0xD800 ? 0xFFFD : c
            glyphs.append((hi == 9 ? 32 : hi == 10 ? 0x21B5 : hi, pair ? lo : 0, n, ink))
            if pair { next = iter.next() }
            used += n
            i += pair ? 2 : 1
        }
        var at = right ? x + width - pad - used * cw : x + pad
        let top = y + (rowH - ch) / 2
        for (c, lo, n, ink) in glyphs {
            if at + n * cw > 0 && at < viewW && c != 32 { glyph(at, top, c, lo, ink, style) }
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
        guard let source, atlas != nil else { return }
        buildGrid(source)
    }

    private func buildGrid(_ s: some GridSource) {
        clampScroll()
        let g = gutterW, h = headH, rule = useDataGridColors ? theme.gridLine : look.rule, accent = theme.link
        let focused = window?.isKeyWindow == true && (window?.firstResponder === self || editSession != nil)
        let x0 = g - scrollX, y0 = h - scrollY
        let rows = rowCount
        let firstRow = max(0, scrollY / rowH), lastRow = min(rows - 1, (scrollY + viewH - h) / rowH)
        let columns = widths.count
        let firstColumn = edges.lastIndex { $0 <= scrollX }.map { min($0, max(0, columns - 1)) } ?? 0
        var lastColumn = firstColumn
        while lastColumn + 1 < columns, edges[lastColumn + 1] < scrollX + viewW - g { lastColumn += 1 }
        let (chosenRows, chosenColumns) = s.chosen
        let preview = pendingFill
        let many = s.anchor != s.head

        if rows > 0, columns > 0, firstRow <= lastRow {
            s.prepare(firstRow...lastRow)
            // The cursor's row, as IDEA marks the current one, and the chosen cells over it.
            rect(g, y0 + s.head.row * rowH, min(viewW, x0 + contentW) - g, rowH, theme.currentLine)
            if many {
                let x = x0 + edges[chosenColumns.lowerBound], y = y0 + chosenRows.lowerBound * rowH
                let selection = useDataGridColors && focused ? theme.selection : tinted(accent, focused ? 0x30 : 0x1C)
                rect(x, y, edges[chosenColumns.upperBound + 1] - edges[chosenColumns.lowerBound], chosenRows.count * rowH, selection)
            }
            for r in firstRow...lastRow {
                let y = y0 + r * rowH
                s.cells(row: r, columns: firstColumn...lastColumn, draw: { c, value, ink, hits in
                    if editingCell == GridCell(row: r, column: c) { return }
                    if preview != nil, chosenRows.contains(r), chosenColumns.contains(c) { return }
                    let x = x0 + edges[c], width = widths[c]
                    for hit in hits {
                        let room = width - 2 * pad
                        let from = min(hit.lowerBound * cw, room), to = min(hit.upperBound * cw, room)
                        rect(x + pad + from, y + (rowH - ch) / 2, to - from, ch, theme.searchMatch)
                    }
                    switch ink {
                    case .plain: text(value, x, y, width: width, theme.fg)
                    case .null: text(value, x, y, width: width, theme.kinds[Int(Kind.comment.rawValue)])
                    case .blob: text(value, x, y, width: width, theme.foldedText)
                    case .syntax(let kinds): text(value, x, y, width: width, theme.fg, kinds: kinds)
                    }
                })
                if let preview, chosenRows.contains(r) {
                    for c in firstColumn...lastColumn where chosenColumns.contains(c) && widths[c] > 0 {
                        if editingCell != GridCell(row: r, column: c) {
                            text(preview.utf16, x0 + edges[c], y, width: widths[c], theme.fg)
                        }
                    }
                }
                rect(g, y + rowH - hair, min(viewW, x0 + contentW) - g, hair, rule)
            }
            let bottom = min(viewH, y0 + rows * rowH)
            for c in firstColumn...lastColumn where widths[c] > 0 { rect(x0 + edges[c + 1] - hair, h, hair, bottom - h, rule) }
            // The cursor: the one cell the keys act on.
            let active = preview == nil ? s.head.column : editingCell?.column ?? s.head.column
            let cx = x0 + edges[active], cy = y0 + s.head.row * rowH, cwidth = widths[active], t = max(2, Int(scale))
            let stroke = tinted(accent, focused ? 0xFF : 0x70)
            if editingCell?.row == s.head.row { rect(cx, cy, cwidth - hair, rowH - hair, theme.bg) }   // the page under the field typed in
            rect(cx, cy, cwidth - hair, t, stroke); rect(cx, cy + rowH - hair - t, cwidth - hair, t, stroke)
            rect(cx, cy, t, rowH - hair, stroke); rect(cx + cwidth - hair - t, cy, t, rowH - hair, stroke)
        }

        // The rows' numbers in the file, over the cells that scroll under them sideways.
        rect(0, h, g, viewH - h, band)
        if rows > 0, firstRow <= lastRow {
            for r in firstRow...lastRow {
                let on = chosenRows.contains(r)
                if on { rect(0, y0 + r * rowH, g - hair, rowH, tinted(accent, 0x18)) }
                text(String(s.number(r)).utf16, 0, y0 + r * rowH, width: g, tinted(theme.fg, on ? 0xC8 : 0x66), right: true)
            }
        }
        rect(g - hair, h, hair, viewH - h, rule)

        // The columns' names, over the cells that scroll under them.
        rect(0, 0, viewW, h, band)
        if columns > 0 {
            let order = s.sortOrder
            for c in firstColumn...lastColumn {
                let x = x0 + edges[c], on = many ? chosenColumns.contains(c) : c == s.head.column
                if on && rows > 0 { rect(max(x, g), 0, min(widths[c], x + widths[c] - g), h - hair, tinted(accent, 0x18)) }
                if widths[c] == 0 { continue }
                let mark = order.mark(column: c)
                let title = c < s.titles.count ? s.titles[c] : ""
                if editingCell != GridCell(row: -1, column: c) {
                    let y = (h - rowH) / 2
                    if mark.isEmpty {
                        text(title.utf16, x, y, width: widths[c], theme.fg)
                    } else {
                        // Clip the name first so a narrow column keeps its sort priority.
                        let labelWidth = widths[c] - mark.utf16.count * cw
                        let used = min(max(0, labelWidth - 2 * pad), displayWidth(title.utf16) * cw)
                        text(title.utf16, x, y, width: labelWidth, theme.fg, style: Kind.bold)
                        text(mark.utf16, x + used, y, width: widths[c] - used, theme.fg, style: Kind.bold)
                    }
                }
                rect(x + widths[c] - hair, 0, hair, h, rule)
            }
        }
        rect(0, 0, g, h, band)                      // the corner, over the names that scroll under it
        rect(g - hair, 0, hair, h, rule)
        rect(0, h - hair, viewW, hair, look.headRule)

        if let message {
            let width = min(viewW, displayWidth(message.utf16) * cw + 2 * pad)
            text(message.utf16, max(0, (viewW - width) / 2), max(h, (viewH - rowH) / 2), width: width, tinted(theme.fg, 0xA8))
        }

        // Where in the rows and the columns the view is: the editor's own scroll bar, down the side and along the foot.
        if let thumb = thumbDown { barDown.fill(&inst, edge: viewW, thumb: thumb, ink: theme.fg, scale: scale) }
        if let thumb = thumbAcross { barAcross.fill(&inst, edge: viewH, thumb: thumb, ink: theme.fg, scale: scale, across: true) }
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
    func frame(of c: GridCell) -> NSRect {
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
    func reveal(_ c: GridCell) {
        guard c.column < widths.count else { return }
        let left = edges[c.column], right = edges[c.column + 1], top = c.row * rowH, bottom = top + rowH
        if left < scrollX { scrollX = left } else if right > scrollX + viewW - gutterW { scrollX = right - (viewW - gutterW) }
        if top < scrollY { scrollY = top } else if bottom > scrollY + viewH - headH { scrollY = bottom - (viewH - headH) }
        clampScroll()
    }

    private enum Place { case cell(GridCell), name(Int), edge(Int), number(Int), corner, nowhere }

    private func place(_ event: NSEvent) -> Place {
        let p = convert(event.locationInWindow, from: nil), x = Int(p.x * scale), y = Int(p.y * scale)
        let inX = x - gutterW + scrollX, inY = y - headH + scrollY
        let column = x < gutterW || inX >= contentW ? nil : edges.lastIndex { $0 <= inX }.map { min($0, widths.count - 1) }
        let row = y < headH || inY < 0 || inY >= contentH ? nil : inY / rowH
        if y < headH {
            if x < gutterW { return .corner }
            if let c = (0..<widths.count).first(where: { widths[$0] > 0 && abs(edges[$0 + 1] - inX) <= Int(4 * scale) }) { return .edge(c) }
            return column.map { .name($0) } ?? .nowhere
        }
        if x < gutterW { return row.map { .number($0) } ?? .nowhere }
        if let row, let column { return .cell(GridCell(row: row, column: column)) }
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
        guard let s = source else { return }
        window?.makeFirstResponder(self)
        dragging = nil
        numbersFrom = nil
        draggingCells = false
        let p = convert(event.locationInWindow, from: nil)
        switch barUnder(event) {   // the bars lie over the cells: a press there is theirs
        case 1: if let thumb = thumbDown { endEditing(commit: true); barDown.take(pointer: Int(p.y * scale), thumb: thumb); dragBars(event) }; return
        case 2: if let thumb = thumbAcross { endEditing(commit: true); barAcross.take(pointer: Int(p.x * scale), thumb: thumb); dragBars(event) }; return
        default: break
        }
        switch place(event) {
        case .cell(let c):
            draggingCells = event.clickCount == 1
            if event.clickCount == 2 { s.openCell(c) } else { s.select(c, extending: event.modifierFlags.contains(.shift)) }
        case .edge(let c):
            if event.clickCount == 2 { resized[c] = nil; layoutColumns(); redraw() }   // back to what its text asks for
            else { dragging = (c, convert(event.locationInWindow, from: nil).x, widths[c]) }
        case .name(let c):
            if event.modifierFlags.contains(.option) { s.selectColumn(c) } else { s.sort(column: c, extending: event.modifierFlags.contains(.shift)) }
        case .number(let r):
            numbersFrom = r
            s.selectRows(r...r)
        case .corner: s.unsorted()
        case .nowhere: break
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let s = source else { return }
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
        s.select(GridCell(row: row, column: column), extending: true)
    }

    override func mouseUp(with event: NSEvent) {
        if dragging != nil { window?.invalidateCursorRects(for: self) }
        if barDown.grab != nil || barAcross.grab != nil { barDown.grab = nil; barAcross.grab = nil; redraw() }
        dragging = nil
        numbersFrom = nil
        draggingCells = false
    }

    /// Each sort item carries the complete order, including key priorities.
    fileprivate func makeHeaderMenu(column: Int?) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        guard let source else { return menu }
        let order = source.sortOrder
        func add(_ title: String, _ keys: [GridSort], checked: Bool = false) {
            let item = menu.addItem(withTitle: title, action: #selector(sortFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = keys
            item.state = checked ? .on : .off
            item.isEnabled = !order.isEmpty || !keys.isEmpty
        }
        if let column {
            let index = order.firstIndex { $0.column == column }
            func sorted(_ ascending: Bool) -> [GridSort] {
                guard let index else { return [GridSort(column: column, ascending: ascending)] }
                var keys = order
                keys[index].ascending = ascending
                return keys
            }
            let direction = index.map { order[$0].ascending }
            add(String(localized: .sheetSortAscending), sorted(true), checked: direction == true)
            add(String(localized: .sheetSortDescending), sorted(false), checked: direction == false)
            if !order.isEmpty {
                if index == nil {
                    menu.addItem(.separator())
                    add(String(localized: .sheetAddSortAscending), order + sorted(true))
                    add(String(localized: .sheetAddSortDescending), order + sorted(false))
                } else if order.count > 1 {
                    add(String(localized: .sheetRemoveFromSort), order.filter { $0.column != column })
                }
            }
        }
        add(String(localized: .sheetClearSorting), [])
        menu.addItem(.separator())
        if let column { addColumnEdits(to: menu, column: column) }
        addColumnItems(to: menu, column: column)
        return menu
    }

    @objc private func sortFromMenu(_ item: NSMenuItem) {
        guard let source, let order = item.representedObject as? [GridSort] else { return }
        source.applySort(order)
    }

    private func addColumnItems(to menu: NSMenu, column: Int?) {
        guard let source, source.columns > 0 else { return }
        let hidden = source.hiddenColumns, canHide = source.columns - hidden.count > 1
        if let column {
            let item = menu.addItem(withTitle: String(localized: .sheetHideColumn), action: #selector(toggleColumn(_:)), keyEquivalent: "")
            item.target = self
            item.tag = column
            item.isEnabled = canHide
        }
        let columns = NSMenu()
        columns.autoenablesItems = false
        for (index, title) in source.titles.enumerated() {
            let item = columns.addItem(withTitle: title.isEmpty ? "C\(index + 1)" : title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.state = hidden.contains(index) ? .off : .on
            item.isEnabled = canHide || hidden.contains(index)
        }
        menu.addItem(withTitle: String(localized: .sheetColumns), action: nil, keyEquivalent: "").submenu = columns
        let all = menu.addItem(withTitle: String(localized: .sheetShowAllColumns), action: #selector(showAllColumns), keyEquivalent: "")
        all.target = self
        all.isEnabled = !hidden.isEmpty
    }

    @objc private func toggleColumn(_ sender: NSMenuItem) {
        guard let source, source.titles.indices.contains(sender.tag) else { return }
        if source.hiddenColumns.remove(sender.tag) != nil {
            columnsChanged()
            source.onCursor?()
        } else {
            source.hide(column: sender.tag)
        }
    }

    @objc private func showAllColumns() { source?.showAllColumns() }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let s = source else { return nil }
        switch place(event) {
        case .cell(let c):
            if !(s.chosen.rows.contains(c.row) && s.chosen.columns.contains(c.column)) { s.select(c) }
        case .number(let r): if !s.chosen.rows.contains(r) { s.selectRows(r...r) }
        case .name(let c), .edge(let c): return s.headerMenu(column: c)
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
        endEditing(commit: true)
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
    func scroll(toRow row: Int) {
        scrollY = atlas == nil ? 0 : row * rowH
        if atlas != nil { clampScroll() }
        // A filter resets the scroll position before reading its first page.
        // Coalesce the loading message and a fast result into one presentation.
        drawWithScreen()
    }

    // MARK: The keys

    override func becomeFirstResponder() -> Bool { redraw(); return true }
    override func resignFirstResponder() -> Bool { redraw(); return true }

    private var page_: Int { max(1, (viewH - headH) / max(1, rowH) - 1) }

    override func keyDown(with event: NSEvent) {
        // F2 opens the cell, as in IDEA.
        if event.keyCode == 120, let s = source { s.openCell(s.head); return }
        interpretKeyEvents([event])
    }
    override func moveUp(_ sender: Any?) { source?.move(rows: -1, columns: 0) }
    override func moveDown(_ sender: Any?) { source?.move(rows: 1, columns: 0) }
    override func moveLeft(_ sender: Any?) { source?.move(rows: 0, columns: -1) }
    override func moveRight(_ sender: Any?) { source?.move(rows: 0, columns: 1) }
    override func moveUpAndModifySelection(_ sender: Any?) { source?.move(rows: -1, columns: 0, extending: true) }
    override func moveDownAndModifySelection(_ sender: Any?) { source?.move(rows: 1, columns: 0, extending: true) }
    override func moveLeftAndModifySelection(_ sender: Any?) { source?.move(rows: 0, columns: -1, extending: true) }
    override func moveRightAndModifySelection(_ sender: Any?) { source?.move(rows: 0, columns: 1, extending: true) }
    override func moveToBeginningOfLine(_ sender: Any?) { if let s = source { s.select(GridCell(row: s.head.row, column: 0)) } }
    override func moveToEndOfLine(_ sender: Any?) { if let s = source { s.select(GridCell(row: s.head.row, column: s.columns - 1)) } }
    override func moveToLeftEndOfLine(_ sender: Any?) { moveToBeginningOfLine(sender) }
    override func moveToRightEndOfLine(_ sender: Any?) { moveToEndOfLine(sender) }
    override func moveToBeginningOfDocument(_ sender: Any?) { if let s = source { s.select(GridCell(row: 0, column: s.head.column)) } }
    override func moveToEndOfDocument(_ sender: Any?) { if let s = source { s.select(GridCell(row: s.rowCount - 1, column: s.head.column)) } }
    override func scrollToBeginningOfDocument(_ sender: Any?) { moveToBeginningOfDocument(sender) }
    override func scrollToEndOfDocument(_ sender: Any?) { moveToEndOfDocument(sender) }
    override func pageDown(_ sender: Any?) { source?.move(rows: page_, columns: 0) }
    override func pageUp(_ sender: Any?) { source?.move(rows: -page_, columns: 0) }
    override func scrollPageDown(_ sender: Any?) { pageDown(sender) }
    override func scrollPageUp(_ sender: Any?) { pageUp(sender) }
    override func insertTab(_ sender: Any?) { source?.move(rows: 0, columns: 1) }
    override func insertBacktab(_ sender: Any?) { source?.move(rows: 0, columns: -1) }
    override func insertNewline(_ sender: Any?) { if let s = source { s.openCell(s.head) } }
    override func deleteBackward(_ sender: Any?) { if source?.rowsChosen == true { rowEditing?.deleteChosen() } else { editing?.clear() } }
    override func deleteForward(_ sender: Any?) { deleteBackward(sender) }
    override func cancelOperation(_ sender: Any?) { if let s = source { s.select(s.head) } }
    override func insertText(_ insertString: Any) {   // typing over a cell replaces what it holds
        guard let s = source, let text = insertString as? String ?? (insertString as? NSAttributedString)?.string, !text.isEmpty else { return }
        editing?.edit(s.head, typed: text)
    }
    override func selectAll(_ sender: Any?) { if let s = source, s.rowCount > 0 { s.selectRows(0...(s.rowCount - 1)) } }
    // The editor's commands on lines, by their own keys, are the table's on rows.
    @objc func duplicateLine(_ sender: Any?) { rowEditing?.duplicate() }
    @objc func deleteLine(_ sender: Any?) { rowEditing?.deleteChosen() }
    @objc func moveLineUp(_ sender: Any?) { rowEditing?.moveRows(-1) }
    @objc func moveLineDown(_ sender: Any?) { rowEditing?.moveRows(1) }
    @objc func startNewLine(_ sender: Any?) { rowEditing?.insertRow(below: true) }
    @objc func startNewLineBefore(_ sender: Any?) { rowEditing?.insertRow(below: false) }
    @objc func undo(_ sender: Any?) { editing?.step(back: true) }
    @objc func redo(_ sender: Any?) { editing?.step(back: false) }
    @objc func copy(_ sender: Any?) { source?.copy() }
    @objc func cut(_ sender: Any?) { editing?.copy(); editing?.clear() }
    @objc func paste(_ sender: Any?) { editing?.paste() }
}
