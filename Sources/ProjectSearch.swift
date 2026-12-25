import AppKit

/// Its content, laid out by hand: the tabs and options, the field, the list, the preview (Text), the status line.
private final class SearchBody: NSView {
    var onLayout: (() -> Void)?, onAppearance: (() -> Void)?
    override var isFlipped: Bool { true }
    override func layout() { super.layout(); onLayout?() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); onAppearance?() }
}

@MainActor private func isDark(_ view: NSView) -> Bool { view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

private final class ResultCell: NSTableCellView {
    let icon = NSImageView(), main = NSTextField(labelWithString: ""), side = NSTextField(labelWithString: "")
    private var shown = NSAttributedString()

    init() {
        super.init(frame: .zero)
        for v in [icon, main, side] { addSubview(v) }
        main.lineBreakMode = .byTruncatingTail
        main.cell?.usesSingleLineMode = true
        side.alignment = .right
        side.lineBreakMode = .byTruncatingHead
        side.font = .systemFont(ofSize: 11.5)
    }
    required init?(coder: NSCoder) { fatalError() }

    func set(icon image: NSImage?, _ text: NSAttributedString, side note: String) {
        icon.image = image
        shown = text
        side.stringValue = note
        paint()
        needsLayout = true
    }

    /// The chosen row is light (`Popup.Row`): its text reads as on any other.
    private func paint() {
        main.attributedStringValue = shown
        side.textColor = .secondaryLabelColor
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        icon.frame = NSRect(x: 16, y: (h - 16) / 2, width: 16, height: 16)
        let text = (side.stringValue as NSString).size(withAttributes: [.font: side.font ?? NSFont.systemFont(ofSize: 11.5)]).width
        let sideW = side.stringValue.isEmpty ? 0 : min(ceil(text) + 8, bounds.width * 0.4)   // (a label's cell has a few points of its own either side)
        side.frame = NSRect(x: bounds.width - sideW - 16, y: (h - 16) / 2, width: sideW, height: 16)
        let x: CGFloat = 40
        main.frame = NSRect(x: x, y: (h - 18) / 2, width: max(0, side.frame.minX - x - 8), height: 18)
    }
}

/// Search in the open folder, as IDEA has it: Go to File (⇧⌘O) finds files by the letters of their names, Find in
/// Files (⇧⌘F) the lines that hold a text, with the file around the chosen one shown below them. One panel over the
/// window with a tab for each, Tab switching between them as in IDEA's Search Everywhere; the files are listed and
/// read off the main thread. Return opens what is chosen, Esc or a click elsewhere closes it.
@MainActor final class ProjectSearch: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSWindowDelegate {
    enum Mode: Int { case files, text }
    nonisolated private static let recentFileLimit = 30
    nonisolated private static let fileResultLimit = 200
    private static let typingDelay: TimeInterval = 0.12

    /// Open the file, at the piece found when there is one (0-based line and columns).
    var onOpen: ((URL, (line: Int, start: Int, end: Int)?) -> Void)?

    private(set) var mode = Mode.files
    private(set) var root: URL?
    private var texts: [Mode: String] = [:]

    private let panel = Popup.Panel(size: NSSize(width: 760, height: 440))
    private let body = SearchBody()
    private let tabs = NSSegmentedControl(labels: [String(localized: .welcomeFiles), String(localized: .projectText)], trackingMode: .selectOne, target: nil, action: nil)
    private let toggles = SearchOption.control(includesSelection: false)
    private let mask = NSTextField()
    private let scope = NSTextField(labelWithString: "")   // where it searches, beside the tabs: IDEA's "Project Files"
    private let field = NSSearchField()
    private let scroll = NSScrollView(), table = NSTableView()
    private let status = NSTextField(labelWithString: ""), place = NSTextField(labelWithString: "")
    private let rule = NSBox()
    private let footer = NSBox(), footerRule = NSBox()   // the status line: a shade off the page, a line over it
    private var preview: EditorView?

    // What the list shows.
    private var files = [(path: String, hits: [Int])]()
    private var filesTotal = 0
    private var hits = [TextHit](), hitFiles = [String](), hitFileCount = 0, searching = false, more = false
    private var generation = 0
    private var job: TextSearch?
    private var pending: DispatchWorkItem?

    override init() {
        super.init()
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.close() }
        // The page's own colour, white in a light theme, as IDEA's popups are: not a grey glass over the editor.
        panel.content = body
        body.onLayout = { [weak self] in self?.arrange() }
        body.onAppearance = { [weak self] in self?.tint() }

        // The macOS 26 capsule (`borderShape`), as the field below is one; the rounded rectangle is the older default.
        tabs.selectedSegment = 0
        tabs.borderShape = .capsule
        tabs.target = self
        tabs.action = #selector(tabChanged)
        tabs.setToolTip(String(localized: .projectFilesHelp), forSegment: Mode.files.rawValue)
        tabs.setToolTip(String(localized: .projectTextHelp), forSegment: Mode.text.rawValue)
        for box in [footer, footerRule] {
            box.boxType = .custom
            box.borderWidth = 0
        }
        scope.lineBreakMode = .byTruncatingMiddle
        scope.cell?.usesSingleLineMode = true
        footer.fillColor = NSColor.labelColor.withAlphaComponent(0.035)
        footerRule.fillColor = .separatorColor
        toggles.target = self
        toggles.action = #selector(togglesChanged)
        toggles.toolTip = String(localized: .projectOptionsHelp)
        mask.placeholderString = String(localized: .projectMaskHint)
        mask.controlSize = .small
        mask.font = .systemFont(ofSize: 11)
        mask.delegate = self
        field.font = .systemFont(ofSize: 15)
        field.controlSize = .large
        field.delegate = self
        field.sendsSearchStringImmediately = true
        field.focusRingType = .default   // the blue ring IDEA's field has while typed in

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row"))
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 24
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.style = .plain
        table.backgroundColor = .clear
        table.refusesFirstResponder = true   // a click chooses; the keyboard stays in the field
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openChosen)
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        status.font = .systemFont(ofSize: 11.5)
        status.textColor = .secondaryLabelColor
        place.font = .systemFont(ofSize: 11.5)
        place.textColor = .secondaryLabelColor
        place.alignment = .right
        place.lineBreakMode = .byTruncatingHead
        rule.boxType = .custom
        rule.borderWidth = 0
        rule.fillColor = .separatorColor
        for v in [tabs, scope, toggles, mask, field, scroll, rule, footer, footerRule, status, place] as [NSView] { body.addSubview(v) }
        tint()
    }

    private func tint() {
        panel.tint(like: body)
    }

    var isShown: Bool { panel.isVisible }
    var isSearchingText: Bool { isShown && mode == .text && searching }

    // MARK: Showing

    /// Opens over `window` in `mode`, searching `root`; `text`, when given, is what to search for (a selection).
    func show(over window: NSWindow, mode: Mode, root: URL, text: String? = nil) {
        if self.root != root { self.root = root; files = []; hits = []; hitFiles = [] }
        self.mode = mode
        if let text, !text.isEmpty { texts[mode] = text }
        let height: CGFloat = mode == .text ? 640 : 440
        let width = min(780, max(520, window.frame.width - 80))
        let frame = NSRect(x: window.frame.midX - width / 2, y: window.frame.maxY - 76 - height, width: width, height: height)
        panel.place(frame)
        if panel.parent == nil { window.addChildWindow(panel, ordered: .above) }
        tabs.selectedSegment = mode.rawValue
        tint()
        showScope(root)
        field.placeholderString = mode == .files ? String(localized: .projectNameHint) : String(localized: .projectTextHint(root.lastPathComponent))
        field.stringValue = texts[mode] ?? ""
        toggles.isHidden = mode != .text
        mask.isHidden = mode != .text
        if mode == .text, preview == nil { makePreview() }
        preview?.isHidden = mode != .text
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        arrange()
        table.reloadData()
        search()
    }

    /// The folder searched, as a folder and its path from the home folder.
    private func showScope(_ root: URL) {
        let font = NSFont.systemFont(ofSize: 12)
        let text = NSMutableAttributedString()
        if let symbol = NSImage(systemSymbolName: "folder", accessibilityDescription: String(localized: .projectFolder))?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)) {
            let tinted = NSImage(size: symbol.size, flipped: false) { rect in
                symbol.draw(in: rect)
                NSColor.secondaryLabelColor.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            let attachment = NSTextAttachment()
            attachment.image = tinted
            attachment.bounds = NSRect(x: 0, y: -1.5, width: symbol.size.width, height: symbol.size.height)
            text.append(NSAttributedString(attachment: attachment))
            text.append(NSAttributedString(string: " "))
        }
        let path = (root.path as NSString).abbreviatingWithTildeInPath
        text.append(NSAttributedString(string: path, attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor]))
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
        scope.attributedStringValue = text
        scope.toolTip = String(localized: .projectScope(root.path))
    }

    func close() {
        guard panel.isVisible else { return }
        job?.cancelled = true
        pending?.cancel()
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    func windowDidResignKey(_ notification: Notification) { close() }

    private func makePreview() {
        let p = EditorView()
        p.readOnly = true
        body.addSubview(p)
        preview = p
    }

    private func arrange() {
        let w = body.bounds.width, h = body.bounds.height
        tabs.sizeToFit()
        tabs.frame.origin = NSPoint(x: 12, y: 12)
        toggles.sizeToFit()
        let maskW: CGFloat = 170
        mask.frame = NSRect(x: w - 14 - maskW, y: 14, width: maskW, height: 20)
        toggles.frame.origin = NSPoint(x: mask.frame.minX - 8 - toggles.frame.width, y: 14)
        let scopeX = tabs.frame.maxX + 14, scopeEnd = mode == .text ? toggles.frame.minX - 12 : w - 14
        let scopeW = min(ceil(scope.attributedStringValue.size().width) + 6, max(0, scopeEnd - scopeX))
        scope.frame = NSRect(x: scopeX, y: tabs.frame.midY - 8, width: scopeW, height: 16)
        field.frame = NSRect(x: 12, y: 44, width: w - 24, height: 30)
        let footer: CGFloat = 26, top: CGFloat = 84
        let listBottom = mode == .text ? top + max(120, (h - top - footer) * 0.42) : h - footer
        scroll.frame = NSRect(x: 0, y: top, width: w, height: listBottom - top)
        table.tableColumns.first?.width = w
        let hair = 1 / (panel.backingScaleFactor > 0 ? panel.backingScaleFactor : 2)
        rule.frame = NSRect(x: 0, y: listBottom, width: w, height: hair)
        rule.isHidden = mode != .text
        preview?.frame = NSRect(x: 0, y: listBottom + hair, width: w, height: max(0, h - footer - listBottom - hair))
        self.footer.frame = NSRect(x: 0, y: h - footer, width: w, height: footer)
        footerRule.frame = NSRect(x: 0, y: h - footer, width: w, height: hair)
        status.frame = NSRect(x: 14, y: h - footer + 5, width: w * 0.45, height: 16)
        place.frame = NSRect(x: w * 0.45 + 20, y: h - footer + 5, width: w * 0.55 - 34, height: 16)
    }

    // MARK: Typing

    func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSTextField === field { texts[mode] = field.stringValue }
        search()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): step(1)
        case #selector(NSResponder.moveUp(_:)): step(-1)
        case #selector(NSResponder.pageDown(_:)), #selector(NSResponder.scrollPageDown(_:)): step(10)
        case #selector(NSResponder.pageUp(_:)), #selector(NSResponder.scrollPageUp(_:)): step(-10)
        case #selector(NSResponder.insertNewline(_:)): openChosen()
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
            guard control === field else { return false }
            switchTo(mode == .files ? .text : .files)
        case #selector(NSResponder.cancelOperation(_:)): close()
        default: return false
        }
        return true
    }

    private func step(_ by: Int) {
        let n = table.numberOfRows
        guard n > 0 else { return }
        let row = max(0, min(n - 1, (table.selectedRow < 0 ? -1 : table.selectedRow) + by))
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @objc private func tabChanged() {
        if let m = Mode(rawValue: tabs.selectedSegment) { switchTo(m) }
    }

    /// The other tab, with what is typed taken along, as IDEA's Search Everywhere keeps its one field across tabs.
    private func switchTo(_ m: Mode) {
        guard let window = panel.parent, let root, m != mode else { return }
        show(over: window, mode: m, root: root, text: field.stringValue)
    }

    @objc private func togglesChanged() { search() }

    /// ⌥⌘C, ⌥⌘W, ⌥⌘X while the panel has the keyboard: its own options, not the editor's Find's.
    var hasKeyboard: Bool { panel.isKeyWindow }
    func toggle(_ option: SearchOption) {
        guard mode == .text, option != .selection else { return }
        option.toggle(in: toggles)
        togglesChanged()
    }

    // MARK: Searching

    private func search() {
        generation += 1
        job?.cancelled = true
        job = nil
        pending?.cancel()
        guard let root else { return }
        let g = generation
        if mode == .files {
            let query = FileQuery(field.stringValue)
            let recent = State.shared.files.map(\.path)
            ProjectFiles.queue.async { [weak self] in
                let all = ProjectFiles.list(root)
                var found = [(path: String, hits: [Int], score: Int)]()
                if query.isEmpty {
                    // Nothing typed: the files opened last in this folder, as IDEA's Go to File starts with.
                    let base = root.path + "/", known = Set(all)
                    found = recent.filter { $0.hasPrefix(base) && known.contains(String($0.dropFirst(base.count))) }
                        .prefix(ProjectSearch.recentFileLimit).map { (String($0.dropFirst(base.count)), [], 0) }
                } else {
                    for f in all { if let m = query.match(f) { found.append((f, m.hits, m.score)) } }
                    found.sort { $0.score != $1.score ? $0.score > $1.score : $0.path.count != $1.path.count ? $0.path.count < $1.path.count : $0.path < $1.path }
                }
                let total = found.count
                let shown = found.prefix(ProjectSearch.fileResultLimit).map { (path: $0.path, hits: $0.hits) }
                DispatchQueue.main.async {
                    guard let self, self.generation == g, self.mode == .files else { return }
                    self.files = shown
                    self.filesTotal = query.isEmpty ? -1 : total
                    self.reload()
                }
            }
        } else {
            hits = []
            hitFileCount = 0
            more = false
            let text = field.stringValue
            guard !text.isEmpty else { searching = false; reload(); return }
            searching = true
            let query = SearchOption.query(text, from: toggles)
            let filter = mask.stringValue
            // A pause in the typing first: each letter would otherwise read the whole folder again.
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.generation == g else { return }
                let search = TextSearch()
                self.job = search
                ProjectFiles.queue.async { [weak self] in
                    let list = TextSearch.masked(ProjectFiles.list(root), filter)
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.generation == g, !search.cancelled else { return }
                        self.hitFiles = list
                        search.run(root: root, files: list, query: query, deliver: { [weak self] rows in
                            guard let self, self.generation == g else { return }
                            let first = self.hits.isEmpty
                            self.hits += rows
                            self.reload(keep: !first)
                        }, done: { [weak self] count, more in
                            guard let self, self.generation == g else { return }
                            self.searching = false
                            self.hitFileCount = count
                            self.more = more
                            self.reload(keep: true)
                        })
                    }
                }
            }
            pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.typingDelay, execute: work)
            reload()
        }
    }

    private func reload(keep: Bool = false) {
        let row = table.selectedRow
        table.reloadData()
        let n = table.numberOfRows
        if n > 0 {
            let chosen = keep && row >= 0 && row < n ? row : 0
            table.selectRowIndexes([chosen], byExtendingSelection: false)
            if !keep { table.scrollRowToVisible(0) }
        }
        if mode == .files {
            if filesTotal < 0 {
                status.stringValue = files.isEmpty ? "" : String(localized: .projectRecentFiles)
            } else if filesTotal == 0 {
                status.stringValue = String(localized: .projectNoFilesFound)
            } else if filesTotal > files.count {
                status.stringValue = String(localized: .projectPartialFiles(filesTotal, files.count))
            } else {
                status.stringValue = String(localized: .projectFileCount(filesTotal))
            }
        } else if field.stringValue.isEmpty {
            status.stringValue = ""
        } else if searching && hits.isEmpty {
            status.stringValue = String(localized: .searchSearching)
        } else {
            let lines = more ? String(localized: .projectMoreLines(hits.count)) : String(localized: .projectLineCount(hits.count))
            let count = searching ? "…" : String(localized: .projectFileCount(hitFileCount))
            status.stringValue = hits.isEmpty ? String(localized: .projectNothingFound) : String(localized: .projectResults(lines, count))
        }
        chosenChanged()
    }

    // MARK: The list

    func numberOfRows(in tableView: NSTableView) -> Int { mode == .files ? files.count : hits.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { Popup.Row() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: NSUserInterfaceItemIdentifier("cell"), owner: nil) as? ResultCell ?? {
            let c = ResultCell()
            c.identifier = NSUserInterfaceItemIdentifier("cell")
            return c
        }()
        if mode == .files {
            let f = files[row]
            let units = Array(f.path.utf16)
            let start = (units.lastIndex(of: 47) ?? -1) + 1
            let name = String(decoding: units[start...], as: UTF16.self), folder = start > 0 ? String(decoding: units[..<(start - 1)], as: UTF16.self) : ""
            let text = NSMutableAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor])
            for h in f.hits where h >= start { text.addAttributes(ProjectSearch.found, range: NSRange(location: h - start, length: 1)) }
            if !folder.isEmpty {
                text.append(NSAttributedString(string: "   " + folder, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]))
            }
            cell.set(icon: ProjectSearch.icon(f.path), text, side: "")
        } else {
            let h = hits[row]
            let path = hitFiles[h.file]
            let text = NSMutableAttributedString(string: h.text, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.labelColor])
            for r in h.ranges where NSMaxRange(r) <= text.length { text.addAttributes(ProjectSearch.found, range: r) }
            cell.set(icon: ProjectSearch.icon(path), text, side: "\((path as NSString).lastPathComponent) \(h.line + 1)")
        }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) { chosenChanged() }

    /// What was found, marked as the tree's speed search marks it.
    private static let found: [NSAttributedString.Key: Any] = [.backgroundColor: NSColor.foundFill, .foregroundColor: NSColor.black]

    private static func icon(_ path: String) -> NSImage? {
        let look = FileIcon.look(for: URL(fileURLWithPath: path))
        let image = look?.image ?? FileIcon.document, tint = look?.tint ?? NSColor.secondaryLabelColor
        guard image.isTemplate else { return image }
        return NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            image.draw(in: rect)
            tint.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }

    // MARK: Choosing

    private var previewed: (path: String, line: Int, query: SearchQuery)?
    private var previewRequest = 0

    /// The chosen row's place under the list, and in Text its file in the preview, at the piece found.
    private func chosenChanged() {
        let row = table.selectedRow
        guard let root else { return }
        if mode == .files {
            place.stringValue = row >= 0 && row < files.count ? files[row].path : ""
            return
        }
        let query = SearchOption.query(field.stringValue, from: toggles)
        guard row >= 0 && row < hits.count else {
            place.stringValue = ""
            // Nothing to show: no file under the list either, as in IDEA — not the last one found, under another query.
            // While a search is still under way the old one stays, rather than blinking out at every letter typed.
            if !searching || query.text.isEmpty {
                previewRequest += 1
                previewed = nil
                preview?.isHidden = true
            }
            return
        }
        let h = hits[row], path = hitFiles[h.file]
        place.stringValue = "\(path):\(h.line + 1)"
        guard let preview else { return }
        if let shown = previewed, shown.path == path {
            preview.isHidden = false
            if shown.query != query { preview.setSearch(query, scope: nil) }   // the same file found again, for another text
            if shown.line != h.line || shown.query != query { preview.reveal(line: h.line, start: h.start, end: h.end, record: false) }
            previewed = (path, h.line, query)
            return
        }
        previewRequest += 1
        let request = previewRequest, url = root.appendingPathComponent(path)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let data = try? DocumentFile.Directory(root)?.read(path, limit: TextSearch.biggest), let text = TextBuffer.decode(data) else { return }
            let language = Language(url: url, lines: text.buffer.lines)
            DispatchQueue.main.async {
                guard let self, self.previewRequest == request, let preview = self.preview else { return }
                self.previewed = (path, h.line, query)
                preview.isHidden = false
                preview.load(text.buffer, language: language)
                preview.setSearch(query, scope: nil)
                preview.reveal(line: h.line, start: h.start, end: h.end, record: false)
            }
        }
    }

    @objc private func openChosen() {
        let row = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        guard let root else { return }
        if mode == .files {
            guard row >= 0 && row < files.count else { NSSound.beep(); return }
            let q = FileQuery(field.stringValue)
            let at = q.line.map { (line: $0 - 1, start: max(0, (q.column ?? 1) - 1), end: max(0, (q.column ?? 1) - 1)) }
            let url = root.appendingPathComponent(files[row].path)
            close()
            onOpen?(url, at)
        } else {
            guard row >= 0 && row < hits.count else { NSSound.beep(); return }
            let h = hits[row]
            let url = root.appendingPathComponent(hitFiles[h.file])
            close()
            onOpen?(url, (h.line, h.start, h.end))
        }
    }

    // MARK: Debug

    /// The tab, the status, the rows (the chosen one marked "<") and what is under the list.
    var summary: [String] {
        let shown = mode == .text ? " | preview " + (preview?.isHidden == false ? previewed.map { "\($0.path):\($0.line + 1) \(preview?.selectedText ?? "")" } ?? "loading" : "none") : ""
        var out = ["\(mode == .files ? "files" : "text") in \(scope.stringValue.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespaces)) | \(field.stringValue) | \(status.stringValue) | \(place.stringValue)" + shown]
        for row in 0..<min(table.numberOfRows, 30) {
            let mark = row == table.selectedRow ? "  <" : ""
            if mode == .files {
                out.append(files[row].path + mark)
            } else {
                let h = hits[row]
                let marked = h.ranges.reversed().reduce(h.text) { s, r in
                    let ns = s as NSString
                    return ns.replacingCharacters(in: r, with: "{" + ns.substring(with: r) + "}")
                }
                out.append("\(hitFiles[h.file]):\(h.line + 1)  \(marked)\(mark)")
            }
        }
        return out
    }
    func debugType(_ text: String) { field.stringValue = text; texts[mode] = text; search() }
    func debugMask(_ text: String) { mask.stringValue = text; search() }
    func debugKey(_ key: String) {
        guard let editor = field.currentEditor() as? NSTextView ?? (panel.makeFirstResponder(field) ? field.currentEditor() as? NSTextView : nil) else { return }
        let selector: Selector
        switch key {
        case "down": selector = #selector(NSResponder.moveDown(_:))
        case "up": selector = #selector(NSResponder.moveUp(_:))
        case "tab": selector = #selector(NSResponder.insertTab(_:))
        case "esc": selector = #selector(NSResponder.cancelOperation(_:))
        default: selector = #selector(NSResponder.insertNewline(_:))
        }
        _ = control(field, textView: editor, doCommandBy: selector)
    }
    var contentForSnapshot: NSView? { panel.content }
    var previewForSnapshot: EditorView? { mode == .text ? preview : nil }
}
