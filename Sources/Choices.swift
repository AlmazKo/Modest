import AppKit

private final class ChoiceTable: NSTableView {
    var onReturn: (() -> Void)?
    var onCancel: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == "\r" { onReturn?() } else { super.keyDown(with: event) }
    }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

/// The popover Go to Declaration opens when a name leads to more than one place — several declarations, or
/// the usages of a declaration: each place's line of code, and the file and line it is in. A click or Return goes there.
final class ChoiceController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    var onPick: ((Navigation.Target) -> Void)?
    var onCancel: (() -> Void)?
    private var targets = [Navigation.Target]()
    private var root: URL?
    private let table = ChoiceTable()
    private let heading = NSTextField(labelWithString: "")
    private static let width: CGFloat = 680

    override func loadView() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("place"))
        column.width = ChoiceController.width - 40
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.headerView = nil
        table.style = .plain   // the chosen row is the popups' own (`Popup.Row`), not the system's blue
        table.rowHeight = 24
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.onReturn = { [weak self] in self?.pick(row: self?.table.selectedRow ?? -1) }
        table.onCancel = { [weak self] in self?.onCancel?() }
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        heading.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        heading.textColor = .secondaryLabelColor
        heading.lineBreakMode = .byTruncatingTail
        let box = NSView(frame: NSRect(x: 0, y: 0, width: ChoiceController.width, height: 200))
        for v in [heading, scroll] {
            v.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(v)
        }
        NSLayoutConstraint.activate([
            heading.topAnchor.constraint(equalTo: box.topAnchor, constant: 10),
            heading.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 18),
            heading.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -18),
            scroll.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -6),
        ])
        view = box
    }

    /// `root`: the folder paths are shown from, when the places are inside it.
    func show(_ result: Navigation.Result, root: URL?) {
        _ = view
        targets = result.targets
        self.root = root
        heading.stringValue = result.usages ? String(localized: .navigationUsages(result.name, targets.count)) : String(localized: .navigationDeclaration(result.name))
        table.reloadData()
        if !targets.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) }
        let height = CGFloat(min(max(targets.count, 1), 14)) * (table.rowHeight + table.intercellSpacing.height) + 44
        preferredContentSize = NSSize(width: ChoiceController.width, height: height)
    }

    func focus() { view.window?.makeFirstResponder(table) }

    @objc private func clicked() { pick(row: table.clickedRow) }

    func pick(row: Int) {
        if targets.indices.contains(row) { onPick?(targets[row]) }
    }

    private func place(_ t: Navigation.Target) -> String {
        var path = t.url.path
        if let root, path.hasPrefix(root.path + "/") { path = String(path.dropFirst(root.path.count + 1)) } else { path = t.url.lastPathComponent }
        return t.line.map { "\(path):\($0 + 1)" } ?? path
    }

    /// Debug: the heading and the rows as text.
    var rows: [String] { [heading.stringValue] + targets.map { "\(place($0))  \($0.text)" } }

    func numberOfRows(in tableView: NSTableView) -> Int { targets.count }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { Popup.Row() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("cell")
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView ?? {
            let cell = NSTableCellView()
            cell.identifier = id
            let label = NSTextField(labelWithString: "")
            label.lineBreakMode = .byTruncatingHead
            label.maximumNumberOfLines = 1
            label.cell?.usesSingleLineMode = true
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(label)
            cell.textField = label
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 16),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -16),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        }()
        let t = targets[row]
        let mono = NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize - 1, weight: .regular)
        // The code gives way to the place: a path cut short would lose its line number.
        let code = t.text.count > 64 ? t.text.prefix(63) + "…" : t.text
        let line = NSMutableAttributedString(string: t.text.isEmpty ? t.url.lastPathComponent : code, attributes: [.font: mono, .foregroundColor: NSColor.labelColor])
        line.append(NSAttributedString(string: "   " + place(t), attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.secondaryLabelColor]))
        cell.textField?.attributedStringValue = line
        return cell
    }
}
