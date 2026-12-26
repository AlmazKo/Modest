import AppKit

final class CommitList: NSTableView {
    var onOpen: (() -> Void)?, onCancel: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: onCancel?()
        case 36, 76: onOpen?()
        default: super.keyDown(with: event)
        }
    }

    func scrollView(_ owner: NSTableViewDelegate & NSTableViewDataSource) -> NSScrollView {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("item"))
        column.resizingMask = .autoresizingMask
        addTableColumn(column)
        headerView = nil
        style = .plain
        backgroundColor = .clear
        rowHeight = 27
        intercellSpacing = .zero
        delegate = owner
        dataSource = owner
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.drawsBackground = false
        scroll.documentView = self
        return scroll
    }

    func refreshVisibleRows() {
        let visible = rows(in: visibleRect)
        guard visible.length > 0 else { return }
        reloadData(forRowIndexes: IndexSet(integersIn: visible.location..<NSMaxRange(visible)), columnIndexes: [0])
    }

    func cell() -> CommitCell {
        let id = NSUserInterfaceItemIdentifier("commit")
        if let cell = makeView(withIdentifier: id, owner: nil) as? CommitCell { return cell }
        let cell = CommitCell()
        cell.identifier = id
        return cell
    }
}

@MainActor final class CommitHistory: NSObject, NSTableViewDelegate, NSTableViewDataSource, NSSearchFieldDelegate, NSWindowDelegate {
    private final class Body: NSView {
        var arrange: (() -> Void)?
        override var isFlipped: Bool { true }
        override func layout() { super.layout(); arrange?() }
    }

    private let panel = Popup.Panel(size: NSSize(width: 782, height: 428))
    private let body = Body(), sidebar = HistorySidebar(), divider = NSBox(), rule = NSBox()
    private let field = NSSearchField(), table = CommitList(), status = NSTextField(labelWithString: "")
    private let hashLabel = NSTextField(labelWithString: ""), scope = NSTextField(labelWithString: "")
    private let sideButton = RoundButton(symbol: "sidebar.left", label: String(localized: .gitBranches), flat: true)
    private let filtersButton = RoundButton(symbol: "line.3.horizontal.decrease", label: String(localized: .gitFilters), flat: true)
    private let columnsButton = RoundButton(symbol: "slider.horizontal.3", label: String(localized: .gitColumns))
    private let author = NSSearchField(), path = NSSearchField(), kind = NSPopUpButton(), first = NSButton(checkboxWithTitle: String(localized: .gitFirstParent), target: nil, action: nil)
    private let clear = RoundButton(symbol: "xmark.circle", label: String(localized: .gitResetFilters), flat: true)
    private let spinner = NSProgressIndicator()
    private lazy var scroll = table.scrollView(self)
    private let review = NSButton(title: String(localized: .gitReview), target: nil, action: nil)
    private var hasMore = false, showFilters = false
    private enum Column: String, CaseIterable {
        case hash, author, date, time
        var title: String {
            switch self {
            case .hash: String(localized: .gitHash)
            case .author: String(localized: .gitAuthor)
            case .date: String(localized: .gitDate)
            case .time: String(localized: .gitTime)
            }
        }
    }
    private var columns = Set((UserDefaults.standard.stringArray(forKey: "commitColumns") ?? ["author", "date", "time"]).compactMap(Column.init(rawValue:)))
    private var showGraph = !UserDefaults.standard.bool(forKey: "hideCommitGraph")
    private var showRefs = !UserDefaults.standard.bool(forKey: "hideCommitLabels")
    private var graph = HistoryGraph()
    private var commits = [Git.Commit]()
    private var references: Git.HistoryRefs?
    private var tips: [String] { sidebar.selection.map { [$0.id] } ?? references?.tips ?? [] }
    private static let searches = DispatchQueue(label: "modest.git.history", qos: .userInitiated)
    private var request: Git.Request?, countRequest: Git.Request?
    private(set) var loading = false
    private let root: URL, branch: String
    private let onReview: ([Git.Commit], [String]) -> Void
    var onClose: (() -> Void)?
    var contentForSnapshot: NSView? { panel.contentView }

    init(root: URL, branch: String, onReview: @escaping ([Git.Commit], [String]) -> Void) {
        self.root = root
        self.branch = branch
        self.onReview = onReview
        super.init()
        panel.delegate = self
        panel.content = body
        panel.title = String(localized: .gitHistory)
        panel.onCancel = { [weak self] in self?.close() }
        body.arrange = { [weak self] in self?.arrange() }
        sidebar.grouped = !UserDefaults.standard.bool(forKey: "flatCommitBranches")
        sidebar.onSelect = { [weak self] in self?.chooseScope() }
        scope.stringValue = String(localized: .gitAllBranches)
        scope.font = .systemFont(ofSize: 12, weight: .medium)
        for label in [status, scope, hashLabel] {
            label.lineBreakMode = .byTruncatingMiddle
            label.cell?.usesSingleLineMode = true
        }
        hashLabel.font = .monospacedSystemFont(ofSize: 11.5, weight: .medium)
        hashLabel.isSelectable = true
        status.font = .systemFont(ofSize: 11.5)
        status.textColor = .secondaryLabelColor
        field.placeholderString = String(localized: .gitSearch)
        author.placeholderString = String(localized: .gitAuthor)
        path.placeholderString = String(localized: .gitPath)
        for f in [field, author, path] {
            f.delegate = self
            f.sendsSearchStringImmediately = true
        }
        kind.addItems(withTitles: [String(localized: .gitAllCommits), String(localized: .gitMerges), String(localized: .gitNonMerges)])
        kind.controlSize = .small
        first.controlSize = .small
        for button in [kind, first, clear] {
            button.target = self
            button.action = #selector(changeFilter(_:))
        }
        table.allowsMultipleSelection = true
        table.allowsTypeSelect = false
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.onOpen = { [weak self] in self?.accept() }
        table.onCancel = { [weak self] in self?.close() }
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        divider.boxType = .separator
        rule.boxType = .separator
        columnsButton.toolTip = String(localized: .gitColumns)
        sideButton.toolTip = String(localized: .gitBranches)
        filtersButton.toolTip = String(localized: .gitFilters)
        clear.toolTip = String(localized: .gitResetFilters)
        sideButton.target = self
        sideButton.action = #selector(toggleSidebar)
        filtersButton.target = self
        filtersButton.action = #selector(toggleFilters)
        columnsButton.target = self
        columnsButton.action = #selector(showColumns)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        review.keyEquivalent = "\r"
        review.target = self
        review.action = #selector(accept)
        for view in [scroll, sidebar, divider, sideButton, scope, field, filtersButton, columnsButton, author, path, kind, first, clear,
                     rule, status, hashLabel, spinner, review] as [NSView] {
            body.addSubview(view)
        }
    }

    private func arrange() {
        let w = body.bounds.width, h = body.bounds.height
        let x: CGFloat = sidebar.isHidden ? 0 : min(182, floor(w * 0.32))
        let width = w - x
        sidebar.frame = NSRect(x: 0, y: 0, width: x, height: h)
        divider.frame = NSRect(x: x - 1, y: 0, width: 1, height: h)
        divider.isHidden = sidebar.isHidden
        sideButton.frame = NSRect(x: x + 7, y: 11, width: 24, height: 22)
        scope.isHidden = !sidebar.isHidden
        let labelWidth: CGFloat = sidebar.isHidden ? min(152, ceil(scope.intrinsicContentSize.width) + 10, width * 0.26) : 0
        scope.frame = NSRect(x: x + 35, y: 14, width: max(0, labelWidth - 7), height: 17)
        field.frame = NSRect(x: x + 35 + labelWidth, y: 9, width: max(60, width - labelWidth - 101), height: 26)
        filtersButton.frame = NSRect(x: w - 61, y: 11, width: 24, height: 22)
        columnsButton.frame = NSRect(x: w - 32, y: 12, width: 21, height: 21)
        let wrap = width < 545
        let inputs = wrap ? width - 27 : width - 278
        let split = floor(inputs * 0.4)
        author.frame = NSRect(x: x + 10, y: 41, width: split, height: 24)
        path.frame = NSRect(x: x + 17 + split, y: 41, width: inputs - split, height: 24)
        let fx = wrap ? x + 10 : w - 254, fy: CGFloat = wrap ? 69 : 42
        kind.frame = NSRect(x: fx, y: fy, width: 104, height: 23)
        first.frame = NSRect(x: fx + 109, y: fy + 2, width: 111, height: 20)
        clear.frame = NSRect(x: w - 33, y: fy, width: 23, height: 22)
        for v in [author, path, kind, first, clear] as [NSView] { v.isHidden = !showFilters }
        let top: CGFloat = showFilters ? fy + 28 : 43
        scroll.frame = NSRect(x: x, y: top, width: width, height: max(0, h - top - 42))
        rule.frame = NSRect(x: x, y: h - 42, width: width, height: 1)
        review.frame = NSRect(x: w - 87, y: h - 37, width: 80, height: 32)
        hashLabel.frame = NSRect(x: x + 15, y: h - 29, width: 62, height: 17)
        let start = x + (hashLabel.stringValue.isEmpty ? 15 : 83)
        status.frame = NSRect(x: start, y: h - 29, width: max(0, w - start - 113), height: 17)
        spinner.frame = NSRect(x: commits.isEmpty ? scroll.frame.midX - 8 : w - 109,
                               y: commits.isEmpty ? scroll.frame.midY - 8 : h - 29, width: 16, height: 16)
    }

    func show(over window: NSWindow) {
        let width = min(782, max(360, window.frame.width - 64)), height = min(428, max(216, window.frame.height - 112))
        sidebar.isHidden = width < 570 || UserDefaults.standard.bool(forKey: "hideCommitSidebar")
        panel.place(NSRect(x: window.frame.midX - width / 2, y: window.frame.maxY - height - 76, width: width, height: height))
        window.addChildWindow(panel, ordered: .above)
        panel.tint(like: field)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        search()
    }

    func windowDidResignKey(_ notification: Notification) { close() }
    func close() {
        guard panel.parent != nil else { return }
        request?.cancel()
        countRequest?.cancel()
        request = nil
        countRequest = nil
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        onClose?()
    }

    @objc private func toggleSidebar() {
        sidebar.isHidden.toggle()
        UserDefaults.standard.set(sidebar.isHidden, forKey: "hideCommitSidebar")
        body.needsLayout = true
        panel.makeFirstResponder(field)
    }

    private func chooseScope() {
        scope.stringValue = sidebar.selection?.name ?? String(localized: .gitAllBranches)
        scope.toolTip = scope.stringValue
        if body.bounds.width < 570 {
            sidebar.isHidden = true
            panel.makeFirstResponder(field)
        }
        search()
    }

    @objc private func toggleFilters() {
        showFilters.toggle()
        filtersButton.on = showFilters || filter.narrowed || filter.firstParent
        body.needsLayout = true
        body.layoutSubtreeIfNeeded()
        panel.makeFirstResponder(showFilters ? author : field)
    }

    private var filter: Git.HistoryFilter {
        Git.HistoryFilter(author: author.stringValue.trimmingCharacters(in: .whitespaces),
                          path: path.stringValue.trimmingCharacters(in: .whitespaces),
                          kind: .init(rawValue: kind.indexOfSelectedItem) ?? .all, firstParent: first.state == .on)
    }

    @objc private func changeFilter(_ sender: NSButton) {
        if sender === clear {
            author.stringValue = ""
            path.stringValue = ""
            kind.selectItem(at: 0)
            first.state = .off
            toggleFilters()
        }
        search()
    }

    func controlTextDidChange(_ notification: Notification) { search() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): accept()
        case #selector(NSResponder.cancelOperation(_:)): close()
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
            guard !commits.isEmpty else { return true }
            let step = selector == #selector(NSResponder.moveDown(_:)) ? 1 : -1
            let row = min(commits.count - 1, max(0, table.selectedRow + step))
            table.selectRowIndexes([row], byExtendingSelection: false)
            table.scrollRowToVisible(row)
        default: return false
        }
        return true
    }

    @objc private func showColumns() {
        let menu = NSMenu()
        for (index, option) in [(String(localized: .gitGroupBranches), sidebar.grouped), (String(localized: .gitGraph), showGraph),
                                (String(localized: .gitLabels), showRefs)].enumerated() {
            let item = menu.addItem(withTitle: option.0, action: #selector(toggleDisplay(_:)), keyEquivalent: "")
            item.tag = index
            item.target = self
            item.state = option.1 ? .on : .off
        }
        menu.addItem(.separator())
        for column in Column.allCases {
            let item = menu.addItem(withTitle: column.title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
            item.representedObject = column.rawValue
            item.target = self
            item.state = columns.contains(column) ? .on : .off
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -3), in: columnsButton)
    }

    @objc private func toggleDisplay(_ sender: NSMenuItem) {
        switch sender.tag {
        case 0:
            sidebar.grouped.toggle()
            UserDefaults.standard.set(!sidebar.grouped, forKey: "flatCommitBranches")
        case 1:
            showGraph.toggle()
            UserDefaults.standard.set(!showGraph, forKey: "hideCommitGraph")
        default:
            showRefs.toggle()
            UserDefaults.standard.set(!showRefs, forKey: "hideCommitLabels")
        }
        table.refreshVisibleRows()
    }

    @objc private func toggleColumn(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let column = Column(rawValue: id) else { return }
        if columns.remove(column) == nil { columns.insert(column) }
        UserDefaults.standard.set(columns.map(\.rawValue), forKey: "commitColumns")
        table.refreshVisibleRows()
    }

    @objc private func scrolled() {
        guard hasMore, !loading, panel.parent != nil else { return }
        let visible = table.rows(in: table.visibleRect)
        if visible.length > 0, NSMaxRange(visible) >= commits.count - 15 { search(moreRows: true) }
    }

    private func search(moreRows: Bool = false) {
        request?.cancel()
        let ticket = Git.Request()
        request = ticket
        let query = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), filter = filter
        loading = true
        hasMore = false
        if !moreRows {
            countRequest?.cancel()
            countRequest = nil
            commits = []
            graph = HistoryGraph()
            table.deselectAll(nil)
            table.reloadData()
            hashLabel.stringValue = ""
            status.stringValue = ""
            review.isEnabled = false
        }
        let skip = commits.count
        body.needsLayout = true
        spinner.startAnimation(nil)
        let delay = skip == 0 && (!query.isEmpty || filter.narrowed) ? 0.15 : 0
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, ticket === request else { return }
            Self.searches.async { [weak self, root, references, selection = sidebar.selection] in
                let snapshot = references ?? Git.HistoryRefs(root: root, request: ticket)
                let page = snapshot.flatMap { refs in
                    Git.history(root, tips: selection.map { [$0.id] } ?? refs.tips, query: query, filter: filter, skip: skip, request: ticket)
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, ticket === request else { return }
                    request = nil
                    spinner.stopAnimation(nil)
                    loading = false
                    if self.references == nil, let snapshot {
                        self.references = snapshot
                        sidebar.install(snapshot.refs, current: branch)
                    }
                    guard let page, let snapshot else {
                        status.stringValue = String(localized: .gitHistoryFailed)
                        return
                    }
                    let priorWidth = graph.width
                    for commit in page.prefix(Git.historyPage) {
                        graph.append(commit, firstParent: filter.firstParent, filtered: filter.narrowed || !query.isEmpty,
                                     labelled: snapshot.labels[commit.id] != nil)
                        commits.append(commit)
                    }
                    if !filter.narrowed && query.isEmpty { sidebar.colors = graph.colors }
                    hasMore = page.count > Git.historyPage
                    table.noteNumberOfRowsChanged()
                    if skip > 0, graph.width != priorWidth {
                        table.refreshVisibleRows()
                    }
                    if commits.isEmpty {
                        status.stringValue = snapshot.tips.isEmpty ? String(localized: .gitNoCommits) : String(localized: .gitNoMatches)
                    } else if skip == 0 {
                        table.selectRowIndexes([0], byExtendingSelection: false)
                        table.scrollRowToVisible(0)
                    }
                }
            }
        }
    }

    private func updateSelection() {
        countRequest?.cancel()
        countRequest = nil
        hashLabel.stringValue = ""
        body.needsLayout = true
        let rows = table.selectedRowIndexes
        review.isEnabled = !rows.isEmpty
        guard let index = rows.first, commits.indices.contains(index) else {
            if !commits.isEmpty { status.stringValue = "" }
            return
        }
        guard rows.count == 1 else {
            status.stringValue = String(localized: .gitCommitCount(rows.count))
            return
        }
        let commit = commits[index]
        hashLabel.stringValue = commit.short
        hashLabel.toolTip = commit.id
        status.stringValue = commit.author
        let ticket = Git.Request()
        countRequest = ticket
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, countRequest === ticket else { return }
            Self.searches.async { [weak self, root] in
                let args = commit.comparison(from: commit.parent) + ["--name-only", "-z", "--"]
                guard let files = Git.run(args, in: root, request: ticket) else { return }
                let count = files.reduce(0) { $0 + ($1 == 0 ? 1 : 0) }
                DispatchQueue.main.async { [weak self] in
                    guard let self, countRequest === ticket else { return }
                    status.stringValue = commit.author + "   ·   " + String(localized: .projectFileCount(count))
                }
            }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { commits.count }
    func tableViewSelectionDidChange(_ notification: Notification) { updateSelection() }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = Popup.Row()
        view.neutral = true
        return view
    }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = table.cell(), commit = commits[row]
        cell.code.stringValue = columns.contains(.hash) ? commit.short : ""
        cell.name.stringValue = commit.subject
        cell.detail.stringValue = columns.contains(.author) ? commit.author : ""
        cell.side.stringValue = [columns.contains(.date) ? commit.date : nil, columns.contains(.time) ? commit.time : nil]
            .compactMap { $0 }.joined(separator: "  ")
        let refs = references?.labels[commit.id] ?? []
        let visible = refs.filter { $0.kind != .remote || $0 == sidebar.selection }
            .sorted { $0 == sidebar.selection && $1 != sidebar.selection }
        cell.configure(graph.rows[row], lanes: showGraph ? graph.width : 0, head: references?.head == commit.id, refs: showRefs ? visible : [])
        cell.toolTip = ([commit.subject, commit.author + "  " + commit.date + " " + commit.time, commit.id] + refs.map(\.name)).joined(separator: "\n")
        return cell
    }

    @objc private func doubleClicked() { if table.clickedRow >= 0 { accept() } }
    @objc private func accept() {
        guard review.isEnabled, !table.selectedRowIndexes.isEmpty else { return }
        let selected = table.selectedRowIndexes.map { commits[$0] }
        let revisions = tips
        close()
        onReview(selected, revisions)
    }

    var summary: [String] {
        [loading ? "loading" : status.stringValue] + commits.enumerated().map { "\(table.isRowSelected($0.offset) ? "*" : "-") \($0.element.short) \($0.element.subject)" }
    }
    func debug(_ step: String) {
        if step == "review" { review.performClick(nil) }
        else if step == "filters" { toggleFilters() }
        else if step.hasPrefix("ref:") {
            let name = String(step.dropFirst(4))
            if let ref = references?.refs.first(where: { $0.name == name }) { sidebar.select(ref) }
        } else if step.hasPrefix("author:") { author.stringValue = String(step.dropFirst(7)); search() }
        else if step.hasPrefix("path:") { path.stringValue = String(step.dropFirst(5)); search() }
        else if step == "first-parent" { first.performClick(nil) }
        else if step == "merges" { kind.selectItem(at: 1); search() }
        else if step.hasPrefix("double:"), let row = Int(step.dropFirst(7)), commits.indices.contains(row - 1) {
            let frame = table.rect(ofRow: row - 1)
            let point = table.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil)
            for count in 1...2 {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: panel.windowNumber, context: nil, eventNumber: count, clickCount: count, pressure: 1) {
                        NSApp.postEvent(event, atStart: false)
                    }
                }
            }
        } else if step == "bottom", !commits.isEmpty { table.scrollRowToVisible(commits.count - 1) }
        else if step == "esc" { close() }
        else if step.hasPrefix("select:") {
            let rows = step.dropFirst(7).split(separator: ":").compactMap { Int($0) }.filter { commits.indices.contains($0 - 1) }
            table.selectRowIndexes(IndexSet(rows.map { $0 - 1 }), byExtendingSelection: false)
        } else { field.stringValue = step; search() }
    }
}
