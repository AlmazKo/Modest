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
        rowHeight = 25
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

    func cell() -> CommitCell {
        let id = NSUserInterfaceItemIdentifier("commit")
        if let cell = makeView(withIdentifier: id, owner: nil) as? CommitCell { return cell }
        let cell = CommitCell()
        cell.identifier = id
        return cell
    }
}

final class CommitCell: NSTableCellView {
    let code = NSTextField(labelWithString: ""), name = NSTextField(labelWithString: "")
    let detail = NSTextField(labelWithString: ""), side = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        for label in [code, name, detail, side] {
            label.cell?.usesSingleLineMode = true
            label.lineBreakMode = .byTruncatingTail
            label.textColor = .secondaryLabelColor
            label.font = .systemFont(ofSize: 11)
            addSubview(label)
        }
        code.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        name.textColor = .labelColor
        name.font = .systemFont(ofSize: 12.5)
        detail.lineBreakMode = .byTruncatingHead
        side.alignment = .right
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let w = bounds.width, y = floor((bounds.height - 16) / 2)
        let start: CGFloat = code.stringValue.isEmpty ? 16 : 85
        let end: CGFloat = side.stringValue.isEmpty ? 0 : max(82, ceil(side.intrinsicContentSize.width) + 8)
        let author: CGFloat = detail.stringValue.isEmpty ? 0 : min(112, w * 0.2)
        code.frame = NSRect(x: 16, y: y, width: start - 16, height: 15)
        name.frame = NSRect(x: start, y: y - 1, width: max(0, w - start - end - author - 24), height: 17)
        side.frame = NSRect(x: w - end - 16, y: y, width: end, height: 15)
        detail.frame = NSRect(x: side.frame.minX - author - 8, y: y, width: author, height: 15)
    }
}

@MainActor final class CommitHistory: NSObject, NSTableViewDelegate, NSTableViewDataSource, NSSearchFieldDelegate, NSWindowDelegate {
    private let panel = Popup.Panel(size: NSSize(width: 610, height: 364))
    private let field = NSSearchField(), table = CommitList()
    private let title = NSTextField(labelWithString: ""), status = NSTextField(labelWithString: "")
    private let columnsButton = RoundButton(symbol: "slider.horizontal.3", label: String(localized: .gitColumns))
    private let spinner = NSProgressIndicator()
    private var spinnerY: NSLayoutConstraint?
    private lazy var scroll = table.scrollView(self)
    private var hasMore = false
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
    private var columns = Set((UserDefaults.standard.stringArray(forKey: "commitColumns") ?? ["hash", "date"]).compactMap(Column.init(rawValue:)))
    private let review = NSButton(title: String(localized: .gitReview), target: nil, action: nil)
    private var commits = [Git.Commit]()
    private var tip: String?
    private static let searches = DispatchQueue(label: "modest.git.history", qos: .userInitiated)
    private var request: Git.Request?
    private(set) var loading = false
    private let root: URL
    private let onReview: ([Git.Commit], String) -> Void
    var onClose: (() -> Void)?

    init(root: URL, branch: String, onReview: @escaping ([Git.Commit], String) -> Void) {
        self.root = root
        self.onReview = onReview
        super.init()
        let body = NSView()
        panel.delegate = self
        panel.content = body
        panel.onCancel = { [weak self] in self?.close() }
        title.stringValue = String(localized: .gitHistory) + "   ·   " + branch
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.lineBreakMode = .byTruncatingMiddle
        title.cell?.usesSingleLineMode = true
        field.placeholderString = String(localized: .gitSearch)
        field.delegate = self
        field.sendsSearchStringImmediately = true
        table.allowsMultipleSelection = true
        table.allowsTypeSelect = false
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.onOpen = { [weak self] in self?.accept() }
        table.onCancel = { [weak self] in self?.close() }
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        let rule = NSBox()
        rule.boxType = .separator
        status.font = .systemFont(ofSize: 11.5)
        status.textColor = .secondaryLabelColor
        columnsButton.toolTip = String(localized: .gitColumns)
        columnsButton.target = self
        columnsButton.action = #selector(showColumns)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        review.keyEquivalent = "\r"
        review.target = self
        review.action = #selector(accept)
        for v in [title, field, scroll, rule, status, columnsButton, spinner, review] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(v)
        }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 16),
            title.trailingAnchor.constraint(equalTo: columnsButton.leadingAnchor, constant: -8),
            columnsButton.widthAnchor.constraint(equalToConstant: 21),
            columnsButton.heightAnchor.constraint(equalToConstant: 21),
            columnsButton.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -12),
            columnsButton.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            title.topAnchor.constraint(equalTo: body.topAnchor, constant: 12),
            field.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 8),
            field.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 12),
            field.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: rule.topAnchor),
            rule.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            rule.bottomAnchor.constraint(equalTo: body.bottomAnchor, constant: -41),
            review.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -12),
            review.centerYAnchor.constraint(equalTo: body.bottomAnchor, constant: -20),
            spinner.widthAnchor.constraint(equalToConstant: 16),
            spinner.heightAnchor.constraint(equalToConstant: 16),
            spinner.centerXAnchor.constraint(equalTo: body.centerXAnchor),
            status.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            status.centerYAnchor.constraint(equalTo: review.centerYAnchor)
        ])
    }

    func show(over window: NSWindow) {
        let width = min(620, max(360, window.frame.width - 64)), height = min(376, max(216, window.frame.height - 112))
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
        request = nil
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        onClose?()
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
        for column in Column.allCases {
            let item = menu.addItem(withTitle: column.title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
            item.representedObject = column.rawValue
            item.target = self
            item.state = columns.contains(column) ? .on : .off
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -3), in: columnsButton)
    }

    @objc private func toggleColumn(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let column = Column(rawValue: id) else { return }
        if columns.remove(column) == nil { columns.insert(column) }
        UserDefaults.standard.set(columns.map(\.rawValue), forKey: "commitColumns")
        table.reloadData()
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
        let query = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        loading = true
        hasMore = false
        if !moreRows {
            commits = []
            table.deselectAll(nil)
            table.reloadData()
            review.isEnabled = false
        }
        let skip = commits.count
        status.stringValue = ""
        spinnerY?.isActive = false
        spinnerY = spinner.centerYAnchor.constraint(equalTo: moreRows ? review.centerYAnchor : scroll.centerYAnchor)
        spinnerY?.isActive = true
        spinner.startAnimation(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + (skip == 0 && !query.isEmpty ? 0.15 : 0)) { [weak self] in
            guard let self, ticket === request else { return }
            Self.searches.async { [weak self, root, tip] in
                let head = tip ?? Git.tip(root, request: ticket)
                let page = head.flatMap { Git.history(root, tip: $0, query: query, skip: skip, request: ticket) }
                DispatchQueue.main.async { [weak self] in
                    guard let self, ticket === request else { return }
                    request = nil
                    self.tip = head
                    spinner.stopAnimation(nil)
                    loading = false
                    guard let page else {
                        status.stringValue = head == nil ? String(localized: .gitNoCommits) : String(localized: .gitHistoryFailed)
                        return
                    }
                    commits += page.prefix(Git.historyPage)
                    hasMore = page.count > Git.historyPage
                    // Appending rows must keep the selection and the scroll gesture in progress.
                    table.noteNumberOfRowsChanged()
                    if commits.isEmpty { status.stringValue = String(localized: .gitNoMatches) }
                    if skip == 0 && !commits.isEmpty {
                        table.selectRowIndexes([0], byExtendingSelection: false)
                        table.scrollRowToVisible(0)
                    }
                    updateSelection()
                }
            }
        }
    }

    private func updateSelection() {
        review.isEnabled = table.numberOfSelectedRows > 0
    }

    func numberOfRows(in tableView: NSTableView) -> Int { commits.count }
    func tableViewSelectionDidChange(_ notification: Notification) { updateSelection() }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { Popup.Row() }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = table.cell(), commit = commits[row]
        cell.code.stringValue = columns.contains(.hash) ? commit.short : ""
        cell.name.stringValue = commit.subject
        cell.detail.stringValue = columns.contains(.author) ? commit.author : ""
        cell.side.stringValue = [columns.contains(.date) ? commit.date : nil, columns.contains(.time) ? commit.time : nil]
            .compactMap { $0 }.joined(separator: "  ")
        cell.needsLayout = true
        cell.toolTip = commit.subject + "\n" + commit.id
        return cell
    }

    @objc private func doubleClicked() { if table.clickedRow >= 0 { accept() } }
    @objc private func accept() {
        guard review.isEnabled, let tip else { return }
        let selected = table.selectedRowIndexes.map { commits[$0] }
        close()
        onReview(selected, tip)
    }

    var summary: [String] {
        [loading ? "loading" : status.stringValue] + commits.enumerated().map { "\(table.isRowSelected($0.offset) ? "*" : "-") \($0.element.short) \($0.element.subject)" }
    }
    func debug(_ step: String) {
        if step == "review" { review.performClick(nil) }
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
