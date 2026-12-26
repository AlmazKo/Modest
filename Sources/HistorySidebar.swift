import AppKit

@MainActor final class HistorySidebar: NSView, NSTableViewDelegate, NSTableViewDataSource, NSSearchFieldDelegate {
    private struct Item {
        let title: String, key: String, depth: Int
        var ref: Git.Reference?
        var folded: Bool?
        var section = false
    }

    private final class Folder {
        var branches = [Git.Reference]()
        var children = [String: Folder]()
    }

    private let table = CommitList(), field = NSSearchField()
    private let find = RoundButton(symbol: "magnifyingglass", label: String(localized: .gitRefSearch), flat: true)
    private let closeFind = RoundButton(symbol: "xmark", label: String(localized: .actionCancel), flat: true)
    private lazy var scroll = table.scrollView(self)
    private var refs = [Git.Reference](), items = [Item]()
    private var closed = Set<String>(), searchClosed = Set<String>()
    private var query: String { field.stringValue.trimmingCharacters(in: .whitespaces) }
    private var current = ""
    var grouped = true { didSet { rebuild() } }
    var colors = [String: Int]() { didSet { table.refreshVisibleRows() } }
    private(set) var selection: Git.Reference?
    var onSelect: (() -> Void)?

    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        table.allowsTypeSelect = false
        table.target = self
        table.action = #selector(choose)
        table.onOpen = { [weak self] in self?.choose() }
        table.onCancel = { [weak self] in self?.window?.cancelOperation(nil) }
        field.placeholderString = String(localized: .gitRefSearch)
        field.sendsSearchStringImmediately = true
        field.delegate = self
        field.isHidden = true
        find.toolTip = field.placeholderString
        find.target = self
        find.action = #selector(toggleFind)
        closeFind.target = self
        closeFind.action = #selector(toggleFind)
        closeFind.isHidden = true
        for v in [scroll, field, closeFind] { addSubview(v) }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.035).cgColor
        let y: CGFloat = field.isHidden ? 11 : 43
        scroll.frame = NSRect(x: 0, y: y, width: bounds.width, height: max(0, bounds.height - y - 5))
        field.frame = NSRect(x: 8, y: 9, width: max(0, bounds.width - 38), height: 26)
        closeFind.frame = NSRect(x: bounds.width - 28, y: 11, width: 22, height: 21)
    }

    func install(_ list: [Git.Reference], current: String) {
        self.current = current
        refs = list
        for ref in list where ref.kind == .remote {
            if let remote = ref.name.split(separator: "/").first { closed.insert("remote/" + remote) }
        }
        rebuild()
    }

    @objc private func toggleFind() {
        field.isHidden.toggle()
        find.isHidden = !field.isHidden
        closeFind.isHidden = field.isHidden
        field.stringValue = ""
        needsLayout = true
        rebuild()
        window?.makeFirstResponder(field.isHidden ? table : field)
    }

    func controlTextDidChange(_ notification: Notification) {
        searchClosed.removeAll()
        rebuild()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) { toggleFind(); return true }
        if selector == #selector(NSResponder.insertNewline(_:)), let ref = items.compactMap(\.ref).first {
            select(ref)
            return true
        }
        return false
    }

    private func rebuild() {
        let text = query, folded = text.isEmpty ? closed : searchClosed
        items = [Item(title: String(localized: .gitAllBranches), key: "all", depth: 0)]
        func add(_ folder: Folder, title: String, key: String, depth: Int = 0, section: Bool = true) {
            guard !folder.branches.isEmpty || !folder.children.isEmpty else { return }
            items.append(Item(title: title, key: key, depth: depth, folded: folded.contains(key), section: section))
            guard !folded.contains(key) else { return }
            let level = section ? 0 : depth + 1
            for ref in folder.branches {
                var name = ref.name
                if ref.kind == .remote { name = String(name.drop(while: { $0 != "/" }).dropFirst()) }
                if grouped && ref.kind != .tag { name = name.split(separator: "/").last.map(String.init) ?? name }
                items.append(Item(title: name, key: key + "/" + name, depth: level, ref: ref))
            }
            for name in folder.children.keys.sorted() {
                if let child = folder.children[name] {
                    add(child, title: name, key: key + "/" + name, depth: level, section: false)
                }
            }
        }
        let local = Folder(), remote = Folder(), tags = Folder()
        for ref in refs where text.isEmpty || ref.name.localizedCaseInsensitiveContains(text) {
            if ref.kind == .tag { tags.branches.append(ref); continue }
            var node = ref.kind == .remote ? remote : local
            let path = ref.name.split(separator: "/").dropLast()
            for part in path.prefix(grouped ? path.count : (ref.kind == .remote ? 1 : 0)) {
                let key = String(part)
                if node.children[key] == nil { node.children[key] = Folder() }
                node = node.children[key]!
            }
            node.branches.append(ref)
        }
        add(local, title: String(localized: .gitLocal), key: "local")
        for (name, folder) in remote.children.sorted(by: { $0.key < $1.key }) {
            add(folder, title: name, key: "remote/" + name)
        }
        tags.branches.reverse()
        add(tags, title: String(localized: .gitTags), key: "tags")
        table.reloadData()
        table.deselectAll(nil)
        if let index = items.firstIndex(where: { $0.folded == nil && $0.ref == selection }) {
            table.selectRowIndexes([index], byExtendingSelection: false)
        }
    }

    @objc private func choose() {
        let row = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        guard items.indices.contains(row) else { return }
        let item = items[row]
        if let folded = item.folded {
            if query.isEmpty {
                if folded { closed.remove(item.key) } else { closed.insert(item.key) }
            } else {
                if folded { searchClosed.remove(item.key) } else { searchClosed.insert(item.key) }
            }
            rebuild()
        } else { select(item.ref) }
    }

    func select(_ ref: Git.Reference?) {
        selection = ref
        if let ref {
            let prefix = ref.kind == .local ? "local/" : ref.kind == .remote ? "remote/" : "tags/"
            closed = closed.filter { !(prefix + ref.name).hasPrefix($0 + "/") }
        }
        if !field.isHidden { toggleFind() }
        else if table.selectedRow < 0 || items[table.selectedRow].ref != ref { rebuild() }
        if table.selectedRow >= 0 { table.scrollRowToVisible(table.selectedRow) }
        onSelect?()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { Popup.Row() }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let key = NSUserInterfaceItemIdentifier(row == 0 ? "allBranches" : "branch")
        let cell = table.makeView(withIdentifier: key, owner: nil) as? NSTableCellView ?? NSTableCellView()
        cell.identifier = key
        let item = items[row]
        let label = cell.textField ?? NSTextField(labelWithString: "")
        if cell.textField == nil {
            cell.addSubview(label)
            cell.textField = label
            label.autoresizingMask = [.width]
            label.cell?.usesSingleLineMode = true
            label.lineBreakMode = .byTruncatingMiddle
        }
        let line = NSMutableAttributedString()
        func symbol(_ name: String, _ size: CGFloat, _ color: NSColor) {
            guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: size, weight: .medium)) else { return }
            let attachment = NSTextAttachment()
            attachment.image = image
            attachment.bounds = NSRect(x: 0, y: -2, width: size + 3, height: size + 3)
            let run = NSMutableAttributedString(attachment: attachment)
            run.addAttribute(.foregroundColor, value: color, range: NSRange(location: 0, length: run.length))
            line.append(run)
            line.append(NSAttributedString(string: " "))
        }
        if let folded = item.folded {
            symbol(folded ? "chevron.right" : "chevron.down", 6, .secondaryLabelColor)
            if !item.section { symbol("folder", 10, .secondaryLabelColor) }
        } else if let ref = item.ref {
            if ref.kind == .tag { symbol("tag", 10, .secondaryLabelColor) }
            else { symbol("circle.fill", 6, colors[ref.id].map(HistoryGraph.color) ?? .tertiaryLabelColor) }
        } else { symbol("point.3.connected.trianglepath.dotted", 11, .controlAccentColor) }
        let font = NSFont.systemFont(ofSize: item.section ? 11 : 12, weight: item.section ? .semibold : .regular)
        line.append(NSAttributedString(string: item.title, attributes: [.font: font, .foregroundColor: item.section ? NSColor.secondaryLabelColor : .labelColor]))
        if let ref = item.ref, ref.kind == .local, ref.name == current {
            line.append(NSAttributedString(string: "  ✓", attributes: [.foregroundColor: NSColor.controlAccentColor, .font: font]))
        }
        label.attributedStringValue = line
        let x = min(16 + CGFloat(item.depth) * 13, table.bounds.width * 0.48)
        cell.frame.size = NSSize(width: table.bounds.width, height: table.rowHeight)
        if row == 0 {
            if find.superview !== cell { cell.addSubview(find) }
            find.frame = NSRect(x: cell.bounds.width - 35, y: 3, width: 23, height: 21)
            find.autoresizingMask = [.minXMargin]
        }
        label.frame = NSRect(x: x, y: 5, width: max(0, table.bounds.width - x - (row == 0 ? 34 : 12)), height: 17)
        cell.toolTip = item.ref?.name ?? item.title
        return cell
    }
}
