import AppKit

/// One heading of a Markdown file, with the headings nested under it.
final class OutlineNode {
    let level: Int, title: String, line: Int
    var children = [OutlineNode]()

    init(level: Int, title: String, line: Int) {
        self.level = level
        self.title = title
        self.line = line
    }
}

enum MarkdownOutline {
    /// "#"-style headings outside code fences, nested by level. A heading that skips levels (### right
    /// under #) simply hangs off the nearest shallower one.
    static func headings(_ lines: TextLines) -> [OutlineNode] {
        var roots = [OutlineNode](), stack = [OutlineNode]()
        var inFence = false
        for (index, l) in lines.enumerated() {
            var i = 0
            while i < l.count && l[i] == 32 { i += 1 }
            if i + 2 < l.count && (l[i] == 96 || l[i] == 126) && l[i + 1] == l[i] && l[i + 2] == l[i] { inFence.toggle(); continue }
            guard !inFence, i < l.count, l[i] == 35 else { continue }
            var j = i
            while j < l.count && l[j] == 35 { j += 1 }
            guard j - i <= 6, j < l.count, l[j] == 32 else { continue }
            var end = l.count
            while end > j && (l[end - 1] == 32 || l[end - 1] == 35) { end -= 1 }   // closing #s are decoration
            let node = OutlineNode(level: j - i, title: String(decoding: l[j..<max(end, j)], as: UTF16.self).trimmingCharacters(in: .whitespaces), line: index)
            while let top = stack.last, top.level >= node.level { stack.removeLast() }
            if let parent = stack.last { parent.children.append(node) } else { roots.append(node) }
            stack.append(node)
        }
        return roots
    }
}

private final class OutlineTable: NSOutlineView {
    var onReturn: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == "\r" { onReturn?() } else { super.keyDown(with: event) }
    }
}

/// The popover behind the toolbar's outline button: the file's headings as a tree; a click (or Return) jumps there.
final class OutlineController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate {
    var onPick: ((Int) -> Void)?
    private var roots = [OutlineNode]()
    private let outline = OutlineTable()

    override func loadView() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("title"))
        column.width = 300   // the default is narrow enough to truncate every title
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        outline.outlineTableColumn = outline.tableColumns[0]
        outline.headerView = nil
        outline.style = .inset
        outline.rowHeight = 24
        outline.indentationPerLevel = 14
        outline.backgroundColor = .clear
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(clicked)
        outline.onReturn = { [weak self] in self?.pick(row: self?.outline.selectedRow ?? -1) }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 340, height: 420))
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false   // its panel has no title bar to keep clear of
        scroll.contentInsets = NSEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)
        view = scroll
    }

    /// Shows the headings, everything expanded, with the section the caret is in selected.
    func show(_ headings: [OutlineNode], caretLine: Int) {
        _ = view
        roots = headings
        outline.reloadData()   // before expanding and selecting, or both land on nothing
        outline.expandItem(nil, expandChildren: true)
        var current = -1
        for row in 0..<outline.numberOfRows {
            if let node = outline.item(atRow: row) as? OutlineNode, node.line <= caretLine { current = row }
        }
        if current >= 0 {
            outline.selectRowIndexes([current], byExtendingSelection: false)
            outline.scrollRowToVisible(current)
        }
        let height = CGFloat(min(max(outline.numberOfRows, 1), 18)) * (outline.rowHeight + outline.intercellSpacing.height) + 32   // the inset style keeps 10 pt clear above and below the rows
        preferredContentSize = NSSize(width: 340, height: height)
    }

    @objc private func clicked() { pick(row: outline.clickedRow) }

    func pick(row: Int) {
        if let node = outline.item(atRow: row) as? OutlineNode { onPick?(node.line) }
    }

    /// Debug: the rows as indented text.
    var rows: [String] {
        (0..<outline.numberOfRows).compactMap { row in
            (outline.item(atRow: row) as? OutlineNode).map {
                String(repeating: "  ", count: outline.level(forRow: row)) + $0.title + " :\($0.line + 1)" + (outline.selectedRow == row ? "  <" : "")
            }
        }
    }

    var tableForSnapshot: NSView { outline }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? OutlineNode)?.children.count ?? roots.count
    }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? OutlineNode)?.children[index] ?? roots[index]
    }
    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { Popup.Row() }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        !((item as? OutlineNode)?.children.isEmpty ?? true)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? OutlineNode else { return nil }
        let id = NSUserInterfaceItemIdentifier("cell")
        let cell = outlineView.makeView(withIdentifier: id, owner: self) as? NSTableCellView ?? {
            let cell = NSTableCellView()
            cell.identifier = id
            let label = NSTextField(labelWithString: "")
            label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(label)
            cell.textField = label
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        }()
        cell.textField?.stringValue = node.title.isEmpty ? String(localized: .outlineUntitled) : node.title
        cell.textField?.font = .systemFont(ofSize: NSFont.systemFontSize, weight: node.level == 1 ? .semibold : .regular)
        cell.textField?.textColor = node.level <= 2 ? .labelColor : .secondaryLabelColor
        return cell
    }
}
