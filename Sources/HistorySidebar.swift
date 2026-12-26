import AppKit

@MainActor final class HistorySidebar: NSView, NSOutlineViewDelegate, NSOutlineViewDataSource, NSSearchFieldDelegate {
    private final class Item {
        var title: String
        let key: String
        let ref: Git.Reference?
        var children = [Item]()
        init(_ title: String, _ key: String, ref: Git.Reference? = nil) {
            self.title = title
            self.key = key
            self.ref = ref
        }
    }

    private let outline = TreeOutlineView(), scroll = NSScrollView(), field = NSSearchField()
    private let highlight = CALayer()
    private let all = NSButton(title: String(localized: .gitAllBranches), target: nil, action: nil)
    private let find = RoundButton(symbol: "magnifyingglass", label: String(localized: .gitRefSearch), flat: true)
    private let closeFind = RoundButton(symbol: "xmark", label: String(localized: .actionCancel), flat: true)
    private var refs = [Git.Reference](), roots = [Item]()
    private var closed = Set<String>(), rebuilding = false
    private var query: String { field.stringValue.trimmingCharacters(in: .whitespaces) }
    private var current = ""
    private var primary: Git.Reference?
    var compact = false { didSet { settingsChanged() } }
    var grouped = true { didSet { rebuild() } }
    var colors = [String: Int]() { didSet { restyle() } }
    private lazy var search = TreeSearch<Item>(outline, label: { $0.title }, restyle: { [weak self] in self?.restyle() },
                                               browse: { [weak self] in self?.browse($0) })

    private func restyle() {
        needsLayout = true
        outline.enumerateAvailableRowViews { [self] row, index in
            if let item = outline.item(atRow: index) as? Item, let cell = row.view(atColumn: 0) as? FileCell {
                configure(cell, item)
            }
        }
    }

    private(set) var selection: Git.Reference? { didSet { needsLayout = true } }
    var onSelect: (() -> Void)?

    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        outline.configureSidebar(in: scroll, owner: self)
        outline.backgroundColor = .clear
        outline.selectionHighlightStyle = .none
        outline.target = self
        outline.action = #selector(clicked)
        outline.doubleAction = #selector(doubleClicked)
        outline.onReturn = { [weak self] in self?.activate(self?.outline.selectedRow ?? -1) }
        outline.onKey = { [weak self] event in
            guard let self else { return false }
            if search.handle(event) { return true }
            if event.keyCode == 126, outline.selectedRow == 0,
               event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
                showAll()
                return true
            }
            if event.keyCode == 53 { window?.cancelOperation(nil); return true }
            return false
        }
        outline.onLeave = { [weak self] in self?.search.end() }
        highlight.cornerRadius = 6
        layer?.insertSublayer(highlight, at: 0)
        all.isBordered = false
        all.alignment = .left
        all.image = FileIcon.branch
        all.imagePosition = .imageLeading
        all.font = outline.treeFont
        all.target = self
        all.action = #selector(showAll)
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
        for v in [scroll, all, find, field, closeFind, search.popup] { addSubview(v) }
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: Settings.changed, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func settingsChanged() {
        outline.updateMetrics(compact: compact)
        all.font = outline.treeFont
        rebuild()
    }

    override func layout() {
        super.layout()
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.035).cgColor
        let width = bounds.width
        let header = NSRect(x: 8, y: 10, width: max(0, width - 16), height: 24)
        all.frame = NSRect(x: 16, y: 10, width: max(0, width - 51), height: 24)
        find.frame = NSRect(x: width - 33, y: 11, width: 23, height: 22)
        highlight.frame = header
        highlight.backgroundColor = NSColor.labelColor.withAlphaComponent(Popup.isDark(self) ? 0.14 : 0.095).cgColor
        highlight.isHidden = selection != nil
        let y: CGFloat = field.isHidden && search.popup.isHidden ? 37 : 70
        if !search.popup.isHidden {
            let width = min(max(0, bounds.width - 24), search.popup.fittingSize.width)
            search.popup.frame = NSRect(x: floor((bounds.width - width) / 2), y: 42, width: width, height: 24)
        }
        scroll.frame = NSRect(x: 0, y: y, width: bounds.width, height: max(0, bounds.height - y - 5))
        field.frame = NSRect(x: 8, y: 42, width: max(0, bounds.width - 38), height: 26)
        closeFind.frame = NSRect(x: bounds.width - 28, y: 44, width: 22, height: 21)
    }

    func install(_ list: [Git.Reference], current: String, primary: Git.Reference? = nil) {
        self.current = current
        self.primary = primary
        refs = list
        for ref in list where ref.kind == .remote {
            if let remote = ref.name.split(separator: "/").first { closed.insert("remote/" + remote) }
        }
        rebuild()
    }

    @objc private func showAll() {
        select(nil)
        if outline.numberOfRows > 0 { outline.scrollRowToVisible(0) }
    }

    @objc private func toggleFind() {
        field.isHidden.toggle()
        closeFind.isHidden = field.isHidden
        field.stringValue = ""
        needsLayout = true
        rebuild()
        window?.makeFirstResponder(field.isHidden ? outline : field)
    }

    func controlTextDidChange(_ notification: Notification) { rebuild() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) { toggleFind(); return true }
        if selector == #selector(NSResponder.insertNewline(_:)) {
            for row in 0..<outline.numberOfRows {
                if let ref = (outline.item(atRow: row) as? Item)?.ref { select(ref); break }
            }
            return true
        }
        return false
    }

    private func rebuild() {
        search.end()
        rebuilding = true
        defer { rebuilding = false }
        let text = query
        let local = Item(String(localized: .gitLocal), "local"), remote = Item("", "remote"), tags = Item(String(localized: .gitTags), "tags")
        var folders = [String: Item]()
        for ref in refs where text.isEmpty || TreeOutlineView.match(ref.name, text) != nil {
            if ref.kind == .tag { tags.children.append(Item(ref.name, "tags/" + ref.name, ref: ref)); continue }
            var parent = ref.kind == .remote ? remote : local
            var parts = ref.name.split(separator: "/", maxSplits: grouped ? Int.max : (ref.kind == .remote ? 1 : 0))
            guard let name = parts.popLast() else { continue }
            for part in parts {
                let key = parent.key + "/" + part
                if let folder = folders[key] { parent = folder; continue }
                let folder = Item(String(part), key)
                folders[key] = folder
                parent.children.append(folder)
                parent = folder
            }
            parent.children.append(Item(String(name), parent.key + "/" + name, ref: ref))
        }
        let compact = Settings.treeCompactFolders
        func arrange(_ parent: Item) {
            parent.children.sort {
                if let primary, ($0.ref == primary) != ($1.ref == primary) { return $0.ref == primary }
                if $0.children.isEmpty != $1.children.isEmpty { return !$0.children.isEmpty }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
            for i in parent.children.indices where !parent.children[i].children.isEmpty {
                var node = parent.children[i]
                while compact, node.children.count == 1, let next = node.children.first, !next.children.isEmpty {
                    next.title = node.title + "/" + next.title
                    node = next
                }
                parent.children[i] = node
                arrange(node)
            }
        }
        arrange(local)
        for folder in remote.children { arrange(folder) }
        tags.children.reverse()
        roots = ([local] + remote.children + [tags]).filter { !$0.children.isEmpty }
        outline.deselectAll(nil)
        outline.reloadData()
        func show(_ item: Item) {
            if !item.children.isEmpty {
                guard !text.isEmpty || !closed.contains(item.key) else { return }
                outline.expandItem(item)
                for child in item.children { show(child) }
            } else if item.ref == selection {
                let row = outline.row(forItem: item)
                if row >= 0 { outline.selectRowIndexes([row], byExtendingSelection: false) }
            }
        }
        for item in roots { show(item) }
    }

    func select(_ ref: Git.Reference?) {
        selection = ref
        if let ref {
            let prefix = ref.kind == .local ? "local/" : ref.kind == .remote ? "remote/" : "tags/"
            closed = closed.filter { !(prefix + ref.name).hasPrefix($0 + "/") }
        }
        if !field.isHidden { toggleFind() }
        else { rebuild() }
        if outline.selectedRow >= 0 { outline.scrollRowToVisible(outline.selectedRow) }
        onSelect?()
    }

    @objc private func clicked() {
        if let item = outline.item(atRow: outline.clickedRow) as? Item { browse(item) }
    }
    @objc private func doubleClicked() { activate(outline.clickedRow) }
    private func activate(_ row: Int) {
        guard let item = outline.item(atRow: row) as? Item else { return }
        if !item.children.isEmpty { outline.toggleFolder(item) }
        else { browse(item) }
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !rebuilding, !search.selecting, field.isHidden, let item = outline.item(atRow: outline.selectedRow) as? Item else { return }
        browse(item)
    }

    private func browse(_ item: Item) {
        guard item.children.isEmpty else { return }
        guard field.isHidden else { select(item.ref); return }
        guard item.ref != selection else { return }
        selection = item.ref
        onSelect?()
    }

    func outlineViewItemDidExpand(_ notification: Notification) { expansionChanged(notification, open: true) }
    func outlineViewItemDidCollapse(_ notification: Notification) { expansionChanged(notification, open: false) }
    private func expansionChanged(_ notification: Notification, open: Bool) {
        guard !rebuilding, let item = notification.userInfo?["NSObject"] as? Item else { return }
        outline.focusDisclosure()
        if search.visibleSearch != nil { search.update(moving: false) }
        guard query.isEmpty else { return }
        if open { closed.remove(item.key) } else { closed.insert(item.key) }
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { ((item as? Item)?.children ?? roots).count }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { ((item as? Item)?.children ?? roots)[index] }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? Item)?.children.isEmpty == false }
    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        outline.guideRow(for: item, owner: self, neutral: true)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
        guard let item = item as? Item else { return nil }
        let cell = outline.fileCell(NSUserInterfaceItemIdentifier("branch"), owner: self)
        configure(cell, item)
        return cell
    }

    private func configure(_ cell: FileCell, _ item: Item) {
        let pinned = primary != nil && item.ref == primary
        let look: FileIcon.Look
        if !item.children.isEmpty { look = .init(image: FileIcon.folder, tint: FileIcon.folderTint) }
        else if item.ref?.kind == .tag, let tag = NSImage(systemSymbolName: "tag", accessibilityDescription: nil) {
            look = .init(image: tag, tint: HistoryGraph.tagColor)
        } else {
            let color = pinned ? HistoryGraph.color(0) : item.ref.flatMap { colors[$0.id] }.map(HistoryGraph.color)
            look = .init(image: FileIcon.branch, tint: color ?? .secondaryLabelColor)
        }
        let active = item.ref?.kind == .local && item.ref?.name == current
        let font = active ? NSFont.boldSystemFont(ofSize: outline.treeFont.pointSize) : outline.treeFont
        let found = search.found[ObjectIdentifier(item)] ?? (query.isEmpty ? [] : TreeOutlineView.match(item.title, query) ?? [])
        let color = pinned ? GitColors.adaptive(0x385F8A, 0x98BFE9) : NSColor.labelColor
        cell.configure(item.title, look: look, font: font, color: color, found: found)
        cell.toolTip = item.ref?.name
    }
}
