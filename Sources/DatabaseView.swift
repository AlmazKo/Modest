import AppKit

/// The controls and data source for a read-only grid. Disk access, including
/// re-reading the full contents of a selected cell, stays off the drawing path.
final class DatabaseView: NSView, GridSource, NSSearchFieldDelegate {
    private typealias Value = SQLiteFile.Value
    private typealias Job = Task<Void, Never>
    private static let maxTextWidth = 36
    let url: URL
    let canvas = GridCanvas()
    var selection = GridSelection()
    var onCursor: (() -> Void)?
    var onPageSize: ((Int) -> Void)?
    var rowCount: Int { blocks.rows }
    private(set) var titles = [String]()
    private(set) var measure = [Int]()

    var sortOrder: [GridSort] { query.order }

    private let table = NSPopUpButton(frame: .zero, pullsDown: false)
    private let structure = RoundButton(symbol: "info.circle", label: String(localized: .databaseStructure), flat: true, weight: .regular)
    private weak var structureInfo: StructureInfo?
    private let filter = NSSearchField()
    private let previous = RoundButton(symbol: "chevron.left", label: String(localized: .databasePrevious), flat: true, weight: .regular)
    private let next = RoundButton(symbol: "chevron.right", label: String(localized: .databaseNext), flat: true, weight: .regular)
    private let pageSizes = RoundButton(symbol: "chevron.down", label: String(localized: .databasePageSize), flat: true, weight: .medium, pointSize: 8)
    private let page = NSButton(title: "", target: nil, action: nil)
    private let refresh = RoundButton(symbol: "arrow.clockwise", label: String(localized: .databaseReload), flat: true, weight: .regular)
    var hiddenColumns = Set<Int>()

    private var database: SQLiteFile?
    private var fields = [SQLiteFile.Column]()
    private typealias Definition = (text: String, kinds: [UInt8])
    private var schemaSQL: Definition?
    private var query = SQLiteFile.Query(table: "")
    // Navigation steps are independent of SQLite reads. Even a 100,000-row
    // step only fetches the blocks around the visible rows.
    private var blocks = GridPages<[Value]>()
    private static let sizes = [500, 1000, 5000, 10_000, 100_000]
    private var pageSize = 1000
    private var current = 0
    private var pageAnchor: (scrollY: Int, row: Int)?
    private var pageCount: Int { rowCount == 0 ? 0 : (rowCount - 1) / pageSize + 1 }
    private var job: Job?, count: Job?, detail: Job?, schemaJob: Job?
    private var popup: Popup.Drop?
    var ready: Bool { job == nil && count == nil && detail == nil && schemaJob == nil && !blocks.loading }

    init(url: URL, pageSize: Int? = nil) {
        self.url = url
        if let pageSize, Self.sizes.contains(pageSize) { self.pageSize = pageSize }
        super.init(frame: .zero)
        canvas.source = self
        canvas.useDataGridColors = true
        addSubview(canvas)
        for (control, action): (NSControl, Selector) in [
            (table, #selector(choose)), (structure, #selector(showStructure)),
            (previous, #selector(back)), (page, #selector(jump)), (pageSizes, #selector(showPageSizes)),
            (next, #selector(forward)), (refresh, #selector(reload))
        ] {
            control.target = self
            control.action = action
            addSubview(control)
        }
        structure.toolTip = String(localized: .databaseStructure)
        table.setAccessibilityLabel(String(localized: .databaseTable))
        filter.setAccessibilityLabel(String(localized: .databaseFilter))
        filter.toolTip = String(localized: .databaseWhereHelp)
        filter.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        (filter.cell as? NSSearchFieldCell)?.sendsWholeSearchString = true
        filter.target = self
        filter.action = #selector(applyFilter)
        pageSizes.toolTip = String(localized: .databasePageSize)
        pageSizes.setAccessibilityRole(.menuButton)
        page.isBordered = false
        page.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        page.toolTip = String(localized: .databasePage)
        filter.placeholderString = String(localized: .databaseFilter)
        filter.delegate = self
        addSubview(filter)
        reload()
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        let w = bounds.width, h: CGFloat = 38
        let paged = pageCount > 1
        let compact = w < 520
        let bar = compact ? 2 * h - 4 : h
        canvas.frame = NSRect(x: 0, y: bar, width: w, height: max(0, bounds.height - bar))
        func place(_ v: NSView, _ x: CGFloat, _ width: CGFloat, _ height: CGFloat = 24, bottom: Bool = false) {
            v.frame = NSRect(x: x, y: (bottom ? bar - h : 0) + (h - height) / 2, width: max(0, width), height: height)
        }
        let digits = ceil(page.intrinsicContentSize.width) + 4
        let arrow: CGFloat = paged ? 22 : 0
        let menu: CGFloat = 18
        let end = compact ? w - 8 : w - 38
        let right = end - (pageCount > 0 ? 2 * arrow + digits + menu : 0)
        let pick = min(260, floor(compact ? w - 76 : w * 0.24))
        place(table, 8, pick)
        place(structure, pick + 14, 24, 22)
        place(refresh, w - 30, 22, 22)
        let start = compact ? 8 : pick + 44
        place(filter, start, right - start - 8, bottom: compact)
        previous.isHidden = !paged
        next.isHidden = !paged
        page.isHidden = pageCount == 0
        pageSizes.isHidden = page.isHidden
        place(previous, right, arrow, 22, bottom: compact)
        place(page, right + arrow, digits, bottom: compact)
        place(pageSizes, end - arrow - menu, menu, 22, bottom: compact)
        place(next, end - arrow, arrow, 22, bottom: compact)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { close() }
    }

    func close() {
        cancel()
        database = nil
    }

    private func cancel() {
        job?.cancel(); job = nil
        count?.cancel(); count = nil
        detail?.cancel(); detail = nil
        cancelSchemaLoad()
        blocks.clear()
        popup?.close(); popup = nil
    }

    /// Check cancellation after hopping back to the main actor too. A result
    /// already queued when the user changed tables must never replace new rows.
    private func run<T: Sendable>(_ work: @escaping @Sendable () async throws -> T,
                                  onFailure: @escaping @MainActor (DatabaseView, Error) -> Void = { $0.reset($1.localizedDescription) },
                                  then: @escaping @MainActor (DatabaseView, T) -> Void) -> Job {
        let deliver: @MainActor @Sendable (Result<T, Error>) -> Void = { [weak self] result in
            guard let self, !Task.isCancelled else { return }
            switch result {
            case .success(let value): then(self, value)
            case .failure(let error): onFailure(self, error)
            }
            self.refresh.busy = !self.ready
            self.onCursor?()
        }
        return Task.detached(priority: .userInitiated) {
            do { await deliver(.success(try await work())) }
            catch { await deliver(.failure(error)) }
        }
    }

    private func reset(_ message: String? = nil, keepWidths: Bool = false) {
        cancel()
        selection = GridSelection()
        if !keepWidths { titles = []; measure = [] }
        canvas.message = message ?? String(localized: .databaseLoading)
        refresh.busy = message == nil
        if keepWidths { canvas.scroll(toRow: 0) } else { canvas.resetLayout() }
        showPage(0)
        onCursor?()
    }

    @objc private func reload() {
        let last = query.table
        reset()
        database = nil
        fields = []
        schemaSQL = nil
        table.removeAllItems()
        filter.stringValue = ""
        filter.textColor = .labelColor
        hiddenColumns.removeAll()
        structure.isEnabled = false
        filter.isEnabled = false
        job = run({ [url] in
            let db = try SQLiteFile(url)
            return (db, try db.tables())
        }) { view, result in
            view.job = nil
            view.database = result.0
            guard !result.1.isEmpty else { view.reset(String(localized: .databaseEmpty)); return }
            for item in result.1 {
                view.table.addItem(withTitle: item.name)
                view.table.lastItem?.image = NSImage(systemSymbolName: item.view ? "eye" : "tablecells", accessibilityDescription: nil)
            }
            if view.table.item(withTitle: last) != nil { view.table.selectItem(withTitle: last) }
            view.choose()
        }
    }

    @objc private func choose() {
        guard let database, let name = table.selectedItem?.title else { return }
        reset()
        fields = []
        schemaSQL = nil
        structure.isEnabled = false
        query = SQLiteFile.Query(table: name)
        filter.stringValue = ""
        filter.isEnabled = false
        hiddenColumns.removeAll()
        job = run({ try database.columns(name) }) { view, fields in
            view.job = nil
            view.fields = fields
            view.structure.isEnabled = true
            view.filter.isEnabled = true
            view.titles = fields.map(\.name)
            view.blocks.size = max(8, min(256, 4096 / fields.count))
            view.fetch()
        }
    }

    private func cancelSchemaLoad() {
        guard let schemaJob else { return }
        schemaJob.cancel()
        self.schemaJob = nil
        structure.busy = false
        refresh.busy = !ready
    }

    @objc private func showStructure() {
        guard let database, !fields.isEmpty else { return }
        if structureInfo != nil { popup?.close(); return }
        if schemaJob != nil { cancelSchemaLoad(); return }
        popup?.close()
        if schemaSQL != nil { presentStructure(); return }
        structure.busy = true
        schemaJob = run({ [name = query.table] in
            try database.schemaSQL(name).map { (text: $0, kinds: SnippetSyntax.sql.kinds($0)) }
        }, onFailure: { view, _ in
            view.presentStructure()
        }) { view, sql in
            view.schemaSQL = sql
            view.presentStructure()
        }
    }

    private func presentStructure() {
        schemaJob = nil
        structure.busy = false
        let limit = min(540, max(320, bounds.width - 16))
        let text = structureText(width: limit)
        let info = StructureInfo(summary: text, sql: schemaSQL, width: min(limit, max(380, ceil(text.size().width) + 32)))
        let drop = Popup.Drop(content: info)
        drop.onClose = { [weak self] in
            self?.structure.on = false
            self?.structureInfo = nil
            self?.popup = nil
        }
        structureInfo = info
        structure.on = true
        popup = drop
        drop.show(under: structure.bounds, of: structure, centered: true)
    }

    private final class StructureInfo: NSViewController {
        private let toggle = DiscItem.makeButton()
        private var showingSQL = false
        private let summary: Popup.Info
        private let sql: Definition?
        private var source: Popup.Info?

        init(summary text: NSAttributedString, sql: Definition?, width: CGFloat) {
            self.sql = sql
            summary = Popup.Info(text: text, width: width, padding: 14)
            super.init(nibName: nil, bundle: nil)
            toggle.target = self
            toggle.action = #selector(toggleSource)
            toggle.isHidden = sql == nil
            updateToggle()
            fit(summary)
            preferredContentSize = summary.preferredContentSize
        }

        required init?(coder: NSCoder) { fatalError() }

        private let inset: CGFloat = 10

        private func fit(_ info: Popup.Info) {
            let size = info.preferredContentSize
            guard !toggle.isHidden, let text = info.textView, let container = text.textContainer,
                  let layout = text.layoutManager else { return }
            // Wrap the first line around the switch without inserting whitespace in the SQL.
            let x = size.width - inset - toggle.frame.width - text.textContainerInset.width - 4
            let height = inset + toggle.frame.height - text.textContainerInset.height
            container.exclusionPaths = [NSBezierPath(rect: NSRect(x: x, y: 0, width: size.width - x, height: height))]
            if size.height < 520 {
                layout.ensureLayout(for: container)
                info.preferredContentSize.height = min(520, ceil(layout.usedRect(for: container).maxY) + 2 * text.textContainerInset.height)
            }
        }

        override func loadView() {
            view = NSView(frame: NSRect(origin: .zero, size: preferredContentSize))
            summary.view.frame = view.bounds
            summary.view.autoresizingMask = [.width, .height]
            view.addSubview(summary.view)
            toggle.autoresizingMask = [.minXMargin, .minYMargin]
            toggle.setFrameOrigin(NSPoint(x: view.bounds.width - inset - toggle.frame.width,
                                         y: view.bounds.height - inset - toggle.frame.height))
            view.addSubview(toggle)
        }

        private func updateToggle() {
            let help = showingSQL ? String(localized: .databaseShowStructure) : String(localized: .databaseShowSQL)
            toggle.image = FindToolbar.markupImage(struck: !showingSQL, label: help)
            toggle.toolTip = help
            toggle.setAccessibilityLabel(help)
        }

        @objc private func toggleSource() {
            guard let sql else { return }
            if source == nil { prepareSource(sql) }
            showingSQL.toggle()
            updateToggle()
            summary.view.isHidden = showingSQL
            source?.view.isHidden = !showingSQL
            guard let visible = showingSQL ? source : summary else { return }
            // Keep the switch under the pointer. AppKit also uses the controller's
            // preferred height when resizing the panel, so cap both at the screen edge.
            if let panel = view.window as? Popup.Panel, let screen = panel.screen {
                var card = panel.convertToScreen(view.convert(view.bounds, to: nil))
                let top = card.maxY
                preferredContentSize.height = min(visible.preferredContentSize.height, top - screen.visibleFrame.minY - 8)
                card.size = preferredContentSize
                card.origin.y = top - card.height
                panel.place(card)
            }
            view.window?.makeFirstResponder(visible.textView)
        }

        private func prepareSource(_ sql: Definition) {
            let theme = Theme.named(Settings.themeFamily, dark: Popup.isDark(view))
            let style = NSMutableParagraphStyle()
            style.lineSpacing = 2
            let text = NSMutableAttributedString(string: sql.text, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                .foregroundColor: NSColor(packed: theme.fg), .paragraphStyle: style])
            text.applyColors(sql.kinds, theme: theme)
            let info = Popup.Info(text: text, width: preferredContentSize.width, padding: 14)
            fit(info)
            info.view.frame = summary.view.frame
            info.view.autoresizingMask = [.width, .height]
            view.addSubview(info.view, positioned: .below, relativeTo: toggle)
            source = info
        }

        func switchMode(sql: Bool) {
            if !toggle.isHidden, showingSQL != sql { toggle.performClick(nil) }
        }

        func scrollToEnd() {
            let info = showingSQL ? source : summary
            info?.textView?.scrollToEndOfDocument(nil)
        }

        var dump: String {
            guard let storage = (showingSQL ? source : summary)?.textView?.textStorage else { return "" }
            let text = storage.string.replacingOccurrences(of: "\n", with: " | ")
            let corner = "@structureSwitch top \(Int(view.bounds.maxY - toggle.frame.maxY)) right \(Int(view.bounds.maxX - toggle.frame.maxX))\n"
            guard showingSQL else { return corner + "@structure " + text }
            var colors = Set<NSColor>()
            storage.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
                if let color = value as? NSColor { colors.insert(color) }
            }
            return corner + "@schemaSQL " + text + "\n@schemaColors \(colors.count)"
        }
    }

    private func structureText(width: CGFloat) -> NSAttributedString {
        let text = NSMutableAttributedString()
        let code = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let widths = fields.map { ($0.name as NSString).size(withAttributes: [.font: code]).width }
        let typeStart = min(floor(width * 0.42), max(94, ceil(widths.max() ?? 0) + 18))
        let row = NSMutableParagraphStyle()
        row.paragraphSpacing = 5
        row.tabStops = [NSTextTab(textAlignment: .left, location: typeStart)]
        row.headIndent = typeStart
        func append(_ value: String, _ color: NSColor) {
            text.append(NSAttributedString(string: value, attributes: [
                .font: code, .foregroundColor: color, .paragraphStyle: row]))
        }
        for (i, field) in fields.enumerated() {
            if i > 0 { append("\n", .labelColor) }
            append(field.name, .labelColor)
            if !field.type.isEmpty {
                append((widths[i] + 8 < typeStart ? "\t" : "  ") + field.type, .secondaryLabelColor)
            }
        }
        return text
    }

    private static func queryFailed(_ view: DatabaseView, _ error: Error) {
        if !view.query.predicate.isEmpty { view.filter.textColor = .notFound }
        view.reset(error.localizedDescription, keepWidths: true)
    }

    private func fetch(sorting: Bool = false) {
        guard let database, !fields.isEmpty else { return }
        if sorting {
            // Leave the last frame on screen during a fast query. Discard its
            // page cache immediately so it cannot serve rows under the new keys.
            cancel()
            selection = GridSelection()
            refresh.busy = false
        } else {
            reset(keepWidths: true)
        }
        colorFilter()
        job = run({ [query, fields, size = blocks.size] in
            try database.page(query, fields, 0..<size)
        }, onFailure: Self.queryFailed) { view, rows in
            view.job = nil
            if rows.count == view.blocks.size {
                view.count = view.run({ [query = view.query, fields = view.fields] in
                    try database.count(query, fields)
                }, onFailure: Self.queryFailed) { grid, total in
                    grid.count = nil
                    grid.blocks.rows = total
                    grid.showPage(0)
                    grid.canvas.drawWithScreen()
                }
            }
            if sorting { view.canvas.scroll(toRow: 0) }
            view.display(rows)
        }
        if sorting, let request = job {
            DispatchQueue.main.asyncAfter(deadline: .now() + GridSort.indicatorDelay) { [weak self] in
                guard let self, job == request else { return }
                refresh.busy = true
                canvas.message = String(localized: .databaseLoading)
                canvas.scroll(toRow: 0)
                showPage(0)
            }
        }
    }

    private func display(_ rows: [[Value]]) {
        head = inSight(head, from: 0)
        anchor = head
        blocks.store(rows, at: 0)
        blocks.rows = rows.count
        canvas.message = rows.isEmpty ? String(localized: query.predicate.isEmpty ? .databaseNoRows : .databaseNoResults) : nil
        if measure.isEmpty {
            measure = titles.map { max(9, displayWidth($0.utf16) + 3) }
            for row in rows.prefix(40) {
                for (i, value) in row.enumerated() {
                    measure[i] = max(measure[i], min(Self.maxTextWidth, displayWidth(value.text.prefix(Self.maxTextWidth).utf16)))
                }
            }
        }
        showPage(0)
        canvas.columnsChanged()
        refresh.busy = !ready
        onCursor?()
    }

    func prepare(_ rows: ClosedRange<Int>) {
        guard let database else { return }
        // Several page starts can clamp to the same viewport near the end.
        if pageAnchor?.scrollY != canvas.scrollY {
            pageAnchor = nil
            let atEnd = rows.lowerBound > 0 && rows.upperBound == rowCount - 1
            let index = atEnd ? pageCount - 1 : rows.lowerBound / pageSize
            if index != current { showPage(index) }
        }
        blocks.prepare(rows) { pages, range in
            run({ [query, fields] in try database.page(query, fields, range) }, onFailure: Self.queryFailed) { view, rows in
                view.blocks.finish(rows, pages: pages)
                view.canvas.drawWithScreen()
            }
        }
        refresh.busy = !ready
    }

    func cells(row: Int, columns: ClosedRange<Int>, draw: (Int, String.UTF16View, GridContent, [Range<Int>]) -> Void) {
        guard let values = blocks[row] else {
            draw(columns.lowerBound, "…".utf16, .plain, [])
            return
        }
        let hidden = hiddenColumns
        for c in columns where !hidden.contains(c) {
            let value = values[c]
            draw(c, value.text.utf16, value.content, [])
        }
    }

    func pageSizeMenu() -> NSMenu {
        let menu = NSMenu()
        for size in Self.sizes {
            let option = item(String(localized: .statusRows(size)), #selector(resizePage(_:)))
            option.tag = size
            option.state = size == pageSize ? .on : .off
            menu.addItem(option)
        }
        return menu
    }

    @objc private func showPageSizes() {
        pageSizeMenu().popUp(positioning: nil, at: NSPoint(x: page.frame.minX, y: page.frame.maxY + 3), in: self)
    }

    @objc private func resizePage(_ sender: NSMenuItem) {
        guard sender.tag != pageSize else { return }
        pageSize = sender.tag
        onPageSize?(pageSize)
        guard rowCount > 0 else { return }
        let row = pageAnchor?.row ?? min(rowCount - 1, canvas.topRow)
        showPage(row / pageSize, anchoredAt: row)
    }

    private func showPage(_ index: Int, anchoredAt row: Int? = nil) {
        pageAnchor = row.map { (canvas.scrollY, $0) }
        current = index
        page.title = "\(index + 1) / \(pageCount)"
        page.isEnabled = pageCount > 1
        previous.isEnabled = index > 0
        next.isEnabled = index + 1 < pageCount
        needsLayout = true
    }

    private func go(_ index: Int) {
        guard (0..<pageCount).contains(index) else { return }
        let row = index * pageSize
        select(GridCell(row: row, column: head.column))
        canvas.scroll(toRow: row)
        showPage(index, anchoredAt: row)
        window?.makeFirstResponder(canvas)
    }

    @objc private func back() { go(current - 1) }
    @objc private func forward() { go(current + 1) }
    @objc private func jump() {
        if let text = Popup.Question.prompt(String(localized: .databasePage), value: String(current + 1),
                                            confirm: String(localized: .actionGo), under: page.bounds, of: page),
           let n = Int(text), n > 0 { go(n - 1) }
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
        let editor = filter.currentEditor() as? NSTextView
        editor?.isAutomaticQuoteSubstitutionEnabled = false
        editor?.isAutomaticDashSubstitutionEnabled = false
        editor?.isAutomaticTextReplacementEnabled = false
        colorFilter()
    }

    func controlTextDidChange(_ obj: Notification) {
        colorFilter()
        if filter.stringValue.isEmpty { applyFilter() }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if filter.textColor != .notFound { colorFilter() }
    }

    private func colorFilter() {
        let editor = filter.currentEditor() as? NSTextView
        guard editor?.hasMarkedText() != true else { return }
        if filter.textColor != .labelColor { filter.textColor = .labelColor }
        let text = editor?.string ?? filter.stringValue
        guard !text.isEmpty else { return }
        // Keep a large pasted predicate off the per-keystroke colouring path.
        guard text.utf8.count <= 16 * 1024 else { filter.textColor = .labelColor; return }
        let theme = Theme.named(Settings.themeFamily, dark: Popup.isDark(filter))
        let kinds = SnippetSyntax.sql.kinds(text)
        if let storage = editor?.textStorage {
            storage.applyColors(kinds, theme: theme)
        } else {
            let value = NSMutableAttributedString(string: text, attributes: [.font: filter.font ?? NSFont.systemFont(ofSize: 12)])
            value.applyColors(kinds, theme: theme)
            filter.attributedStringValue = value
        }
    }

    @objc private func applyFilter() {
        let text = filter.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fields.isEmpty, text != query.predicate || blocks.cached.isEmpty else { return }
        query.predicate = text
        fetch()
    }

    func applySort(_ order: [GridSort]) {
        guard order != query.order else { return }
        query.order = order
        fetch(sorting: true)
    }

    @objc private func copySQL() {
        detail?.cancel()
        refresh.busy = true
        detail = run({ [query, fields, hiddenColumns] in
            try query.statement(fields, .export(hidden: hiddenColumns))
        }, onFailure: Self.showError, then: Self.writeCopy)
    }

    private static func writeCopy(_ view: DatabaseView, _ text: String) {
        view.detail = nil
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    func addHeaderItems(to menu: NSMenu) {
        if !blocks.cached.isEmpty {
            menu.addItem(.separator())
            menu.addItem(item(String(localized: .databaseCopySQL), #selector(copySQL)))
        }
    }

    func addRowItems(to menu: NSMenu) {
        menu.addItem(item(String(localized: .databaseViewValue), #selector(viewCell)))
        menu.addItem(item(String(localized: .databaseCopySQL), #selector(copySQL)))
    }

    @objc private func viewCell() { showValue(head) }

    func copy() {
        guard rowCount > 0, let database else { return }
        let rows = chosen.rows, visible = chosenColumns
        guard !visible.isEmpty else { return }
        detail?.cancel()
        refresh.busy = true
        detail = run({ [query, fields] in
            return try database.copy(query, fields, rows: rows, fields: visible)
        }, onFailure: Self.showError, then: Self.writeCopy)
    }

    private static func showError(_ view: DatabaseView, _ error: Error) {
        view.detail = nil
        Popup.Question.ask(error.localizedDescription, confirm: String(localized: .actionOk), under: view.canvas.frame(of: view.head), of: view.canvas) {}
    }

    private enum Preview: Sendable {
        case image(PictureSource)
        case text(String)
        case snippet(SnippetPreview)

        init(_ value: Value) {
            if let data = value.blob {
                if let picture = PictureSource.read(URL(fileURLWithPath: "/cell.png"), data: data, density: 1, maxPixels: 16_000_000) {
                    self = .image(picture)
                } else {
                    let bytes = data.prefix(4096)
                    let lines = stride(from: 0, to: bytes.count, by: 16).map { offset in
                        bytes.dropFirst(offset).prefix(16).map { String(format: "%02X", $0) }.joined(separator: " ")
                    }
                    self = .text(value.text + "\n" + lines.joined(separator: "\n") + (data.count > bytes.count ? "\n…" : ""))
                }
            } else if let syntax = SnippetSyntax(cell: value.text) {
                self = .snippet(SnippetPreview(value.text, syntax: syntax))
            } else {
                self = .text(value.text)
            }
        }
    }

    // Decide from the cached row before starting a full-value read. View Value
    // remains an explicit way to inspect any value, including binary data.
    static func opensPreview(_ value: SQLiteFile.Value) -> Bool {
        switch value.content {
        case .null, .blob: return false
        case .syntax where SnippetSyntax(cell: value.text) == .json: return true
        default:
            return value.text.utf8.contains(10) || value.text.utf8.contains(13) ||
                displayWidth(value.text.utf16) > maxTextWidth
        }
    }

    func openCell(_ cell: GridCell) {
        guard let row = blocks[cell.row], row.indices.contains(cell.column), Self.opensPreview(row[cell.column]) else { return }
        showValue(cell)
    }

    private func showValue(_ cell: GridCell) {
        guard rowCount > 0, let database else { return }
        cancelSchemaLoad()
        detail?.cancel()
        refresh.busy = true
        detail = run({ [query, fields] in
            try Preview(database.value(query, fields, at: cell))
        }, onFailure: Self.showError) { view, preview in
            view.detail = nil
            guard view.head == cell, view.structureInfo == nil, view.schemaJob == nil else { return }
            let content = NSViewController()
            switch preview {
            case .image(let image):
                content.view = PictureCanvas(preview: image, url: view.url)
            case .snippet(let preview):
                let editor = EditorView()
                editor.loadPreview(preview)
                content.view = editor
            case .text(let text):
                let editor = EditorView()
                editor.load(TextBuffer(string: text), language: .plain)
                editor.readOnly = true
                content.view = editor
            }
            content.preferredContentSize = NSSize(width: min(560, view.bounds.width), height: min(320, view.bounds.height))
            view.popup?.close()
            let popup = Popup.Drop(content: content)
            popup.onClose = { [weak view] in view?.popup = nil }
            view.popup = popup
            popup.show(under: view.canvas.frame(of: cell), of: view.canvas, centered: true)
            popup.focus(content.view)
        }
    }

    var positionStatus: String {
        guard rowCount > 0 else { return "" }
        let column = head.column - hiddenColumns.count { $0 < head.column }
        return "\(head.row + 1):\(column + 1)"
    }

    var status: String {
        if count != nil { return String(localized: .databaseLoading) }
        guard !titles.isEmpty else { return "" }
        return String(localized: .statusRows(rowCount)) + ", " + String(localized: .statusColumns(columns - hiddenColumns.count))
    }

    var summary: String {
        let value = blocks[head.row]?[head.column].text
        let visibility = hiddenColumns.isEmpty ? "" : " hidden \(hiddenColumns.sorted())"
        let info = structureInfo.map { "\n" + $0.dump } ?? (popup == nil ? "" : "\n@cellPreview")
        return "\(query.table) data \(rowCount)x\(columns) page \(page.title) cached \(blocks.cached.keys.sorted()) cell \(head.row):\(head.column) \(value ?? canvas.message ?? "")\(visibility)\(info)\n@pageSize \(pageSize)"
    }

    func debug(_ step: String) {
        let args = step.split(separator: ":", maxSplits: 1)
        let text = args.count == 2 ? String(args[1]) : ""
        let n = Int(text) ?? 0
        switch args.first {
        case "table": table.selectItem(withTitle: text); choose()
        case "structure":
            if text.isEmpty { structure.performClick(nil) }
            else if text == "end" { structureInfo?.scrollToEnd() }
            else { structureInfo?.switchMode(sql: text == "sql") }
        case "sort", "then": if titles.indices.contains(n) { sort(column: n, extending: args.first == "then") }
        case "sortmenu":
            let parts = text.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, let column = Int(parts[0]), titles.indices.contains(column) else { return }
            let menu = headerMenu(column: column)
            let index = menu.indexOfItem(withTitle: String(parts[1]))
            if index >= 0, menu.item(at: index)?.isEnabled == true { menu.performActionForItem(at: index) }
        case "where", "clear":
            filter.stringValue = text
            filter.sendAction(filter.action, to: filter.target)
        case "hide", "show":
            let menu = headerMenu(column: args.first == "hide" ? n : nil)
            let title = args.first == "hide" ? String(localized: .sheetHideColumn) : String(localized: .sheetShowAllColumns)
            let index = menu.indexOfItem(withTitle: title)
            if index >= 0, menu.item(at: index)?.isEnabled == true { menu.performActionForItem(at: index) }
        case "toggle":
            if titles.indices.contains(n), let options = headerMenu(column: nil).item(withTitle: String(localized: .sheetColumns))?.submenu,
               options.item(at: n)?.isEnabled == true { options.performActionForItem(at: n) }
        case "pagesize":
            let menu = pageSizeMenu()
            if let index = menu.items.firstIndex(where: { $0.tag == n }) { menu.performActionForItem(at: index) }
        case "page": go(n - 1)
        case "scroll": canvas.scroll(toRow: n)
        case "next": forward()
        case "previous": back()
        case "reload": reload()
        case "open": select(GridCell(row: head.row, column: n)); openCell(head)
        case "view": viewCell()
        default: break
        }
    }
}

private extension NSMutableAttributedString {
    @MainActor func applyColors(_ kinds: [UInt8], theme: Theme) {
        guard length == kinds.count else { return }
        let colors = theme.kinds.map { NSColor(packed: $0) }
        beginEditing()
        var start = 0
        while start < kinds.count {
            var end = start + 1
            while end < kinds.count, kinds[end] == kinds[start] { end += 1 }
            addAttribute(.foregroundColor, value: colors[Int(kinds[start])],
                         range: NSRange(location: start, length: end - start))
            start = end
        }
        endEditing()
    }
}
