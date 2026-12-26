import AppKit

enum TreeIcon {
    static let width: CGFloat = 16, gap: CGFloat = 3
    static let indent = width + gap
    static let disclosure = width + 2 * gap
}

/// Shared by the file sidebar, Git history, Git review and the Markdown heading list.
final class TreeOutlineView: NSOutlineView {
    var onReturn: (() -> Void)?
    var onCommandReturn: (() -> Void)?   // ⌘↩: the chosen folder becomes the tree's root
    /// The speed search sees each key first; true when it took it.
    var onKey: ((NSEvent) -> Bool)?
    var onLeave: (() -> Void)?

    func configure(column name: String, style: NSTableView.Style, width: CGFloat? = nil) {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(name))
        if let width { column.width = width }
        column.resizingMask = .autoresizingMask
        addTableColumn(column)
        columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        outlineTableColumn = column
        headerView = nil
        self.style = style
        indentationPerLevel = TreeIcon.indent
    }

    func configureSidebar(in scroll: NSScrollView, owner: NSOutlineViewDataSource & NSOutlineViewDelegate) {
        configure(column: "name", style: .sourceList)
        updateMetrics()
        dataSource = owner
        delegate = owner
        allowsTypeSelect = false
        scroll.documentView = self
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay      // over the rows, not a strip of its own beside them
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false   // it begins under the heading, not under the toolbar
    }

    private(set) var treeFont = NSFont.systemFont(ofSize: 13)
    private(set) var showsGuides = true

    func updateMetrics(compact: Bool = false) {
        let size = compact ? max(8, Settings.treeSize - 1) : Settings.treeSize
        indentationPerLevel = compact ? 12 : TreeIcon.indent
        treeFont = .systemFont(ofSize: size)
        showsGuides = Settings.treeGuides
        let height = ceil(size * 1.2) + CGFloat(compact ? min(3, Settings.treeSpacing) : Settings.treeSpacing)
        if rowHeight != height { rowHeight = height }
    }

    func toggleFolder(_ item: Any) {
        isItemExpanded(item) ? collapseItem(item) : expandItem(item)
    }

    func focusDisclosure() {
        // AppKit's disclosure button can take a click without sending mouseDown to the outline.
        // Expanding the path to a file from code must leave the editor's focus alone.
        if let event = NSApp.currentEvent, event.window === window,
           event.type == .leftMouseDown || event.type == .leftMouseUp {
            let point = convert(event.locationInWindow, from: nil)
            let row = self.row(at: point)
            if row >= 0, frameOfOutlineCell(atRow: row).contains(point) {
                onLeave?()
                window?.makeFirstResponder(self)
            }
        }
    }

    override func makeView(withIdentifier id: NSUserInterfaceItemIdentifier, owner: Any?) -> NSView? {
        let view = super.makeView(withIdentifier: id, owner: owner)
        if id == NSOutlineView.disclosureButtonIdentifier, let button = view as? NSButton {
            button.imagePosition = .imageOnly   // center the native chevron within the wider target
        }
        return view
    }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        guard event.charactersIgnoringModifiers == "\r" else { super.keyDown(with: event); return }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function])
        if flags == .command, let onCommandReturn { onCommandReturn() } else { onReturn?() }
    }
    override func mouseDown(with event: NSEvent) { onLeave?(); super.mouseDown(with: event) }
    override func resignFirstResponder() -> Bool { onLeave?(); return super.resignFirstResponder() }

    func guideX(_ level: Int) -> CGFloat { slotX(level) + TreeIcon.disclosure / 2 }

    private func slotX(_ level: Int) -> CGFloat {
        rect(ofColumn: 0).minX + CGFloat(level) * indentationPerLevel
    }

    override func frameOfOutlineCell(atRow row: Int) -> NSRect {
        let frame = super.frameOfOutlineCell(atRow: row)
        guard !frame.isEmpty else { return frame }
        return NSRect(x: slotX(level(forRow: row)), y: frame.minY, width: TreeIcon.disclosure, height: frame.height)
    }

    // AppKit still reserves the original disclosure width, including on rows without a button.
    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        let frame = super.frameOfCell(atColumn: column, row: row)
        guard column == 0, !frame.isEmpty else { return frame }
        let x = slotX(level(forRow: row)) + TreeIcon.disclosure
        return NSRect(x: x, y: frame.minY, width: max(0, frame.maxX - x), height: frame.height)
    }

    // Branches open and close at once: AppKit would slide the rows in and out.
    private func instantly(_ change: () -> Void) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            change()
            CATransaction.commit()
        }
    }

    // A folder read off the main thread gets its children after expandItem has returned.
    override func reloadItem(_ item: Any?, reloadChildren: Bool) {
        instantly { super.reloadItem(item, reloadChildren: reloadChildren) }
    }

    override func expandItem(_ item: Any?, expandChildren: Bool) {
        instantly { super.expandItem(item, expandChildren: expandChildren) }
    }

    override func collapseItem(_ item: Any?, collapseChildren: Bool) {
        instantly { super.collapseItem(item, collapseChildren: collapseChildren) }
    }
}

@MainActor final class TreeSearch<Node: AnyObject> {
    private unowned let outline: TreeOutlineView
    private let label: (Node) -> String, restyle: () -> Void, browse: (Node) -> Void
    private(set) var selecting = false

    init(_ outline: TreeOutlineView, label: @escaping (Node) -> String, restyle: @escaping () -> Void, browse: @escaping (Node) -> Void) {
        self.outline = outline
        self.label = label
        self.restyle = restyle
        self.browse = browse
        popup.isHidden = true
    }

    private func quietlySelect(_ row: Int) {
        selecting = true
        outline.selectRowIndexes([row], byExtendingSelection: false)
        outline.scrollRowToVisible(row)
        selecting = false
    }

    /// Typing in the tree looks for a name among the rows on screen — what the open folders hold, not what is folded
    /// away — as IDEA's speed search does: the parts found are tinted, the selection goes to the first row that has
    /// them, ↑ ↓ go from one such row to the next, Return opens it; Esc, a click or the keyboard leaving ends it.
    /// Going from row to row opens nothing; only a search that leaves one file shows it, as the arrows would.
    private var query = ""
    private(set) var found = [ObjectIdentifier: [NSRange]]()
    private var foundRows = [Int]()
    let popup = SearchPopup()
    var visibleSearch: String? { popup.isHidden ? nil : query }

    func handle(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        switch event.keyCode {
        case 53:   // Esc
            guard !query.isEmpty else { return false }
            end()
        case 51:   // Delete
            guard !query.isEmpty else { return false }
            if query.count == 1 {
                end()
            } else {
                query.removeLast()
                update()
            }
        case 125, 126:   // ↓ ↑
            guard !query.isEmpty else { return false }
            step(event.keyCode == 125 ? 1 : -1)
        case 36, 76:   // Return
            guard !query.isEmpty else { return false }
            open()
        default:
            guard let typed = event.characters, typed.count == 1, let scalar = typed.unicodeScalars.first,
                  scalar.value >= 32, scalar.value < 0xF700, !(query.isEmpty && typed == " ") else { return false }
            type(typed)
        }
        return true
    }

    /// Longer than this a name is not looked for: the keys after it are let go.
    static var queryLimit: Int { 24 }

    func type(_ text: String) {
        let longer = String((query + text).prefix(Self.queryLimit))
        guard longer != query else { return }
        query = longer
        // Esc is caught as it comes in, before AppKit hands it out: in the active window it never reached the tree.
        if escapes == nil {
            escapes = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.keyCode == 53, event.window === self.outline.window,
                      event.modifierFlags.intersection([.command, .control, .option]).isEmpty, !self.query.isEmpty else { return event }
                self.end()
                return nil
            }
        }
        update()
    }
    private var escapes: Any?

    /// The rows are found again; the selection stays where it is if its row still matches, else goes to the next one that does.
    func update(moving: Bool = true) {
        found.removeAll()
        foundRows.removeAll()
        for row in 0..<outline.numberOfRows {
            guard let node = outline.item(atRow: row) as? Node, let parts = TreeOutlineView.match(label(node), query) else { continue }
            found[ObjectIdentifier(node)] = parts
            foundRows.append(row)
        }
        if moving, let row = foundRows.first(where: { $0 >= max(outline.selectedRow, 0) }) ?? foundRows.first { quietlySelect(row) }
        popup.show(query, missed: foundRows.isEmpty)
        restyle()
        if moving, foundRows.count == 1, let node = outline.item(atRow: foundRows[0]) as? Node { browse(node) }
    }

    func step(_ by: Int) {
        let at = outline.selectedRow
        if let row = by > 0 ? foundRows.first(where: { $0 > at }) : foundRows.last(where: { $0 < at }) { quietlySelect(row) }
    }

    func open() {
        end()
        outline.onReturn?()
    }

    func end() {
        guard !query.isEmpty else { return }
        if let escapes { NSEvent.removeMonitor(escapes) }
        escapes = nil
        popup.isHidden = true
        query = ""
        found.removeAll()
        foundRows.removeAll()
        restyle()
    }
}

extension TreeOutlineView {
    /// Where `query` is in `name`: as one piece anywhere in it, or failing that letter by letter from the starts of
    /// its words — "ctm" finds CopyTradingModule, "ab-c" ab-config. Case does not matter. Nil when it is not there.
    static func match(_ name: String, _ query: String) -> [NSRange]? {
        let n = name as NSString
        let whole = n.range(of: query, options: [.caseInsensitive, .diacriticInsensitive])
        if whole.location != NSNotFound { return [whole] }
        let chars = Array(name.utf16), wanted = Array(query.lowercased().utf16)
        func lower(_ c: UInt16) -> UInt16 { c >= 65 && c <= 90 ? c + 32 : c }
        func letter(_ c: UInt16) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c > 127 }
        func starts(_ i: Int) -> Bool {
            if i == 0 { return true }
            let c = chars[i], b = chars[i - 1]
            if !letter(b) { return letter(c) || c == wanted.first }
            return (c >= 65 && c <= 90 && !(b >= 65 && b <= 90)) || (c >= 48 && c <= 57 && !(b >= 48 && b <= 57))
        }
        var parts = [NSRange](), q = 0, last = -2
        for i in chars.indices where q < wanted.count {
            guard lower(chars[i]) == wanted[q], i == last + 1 || starts(i) || !letter(wanted[q]) else { continue }
            if i == last + 1, var piece = parts.popLast() { piece.length += 1; parts.append(piece) } else { parts.append(NSRange(location: i, length: 1)) }
            last = i
            q += 1
        }
        return q == wanted.count ? parts : nil
    }
}

final class SearchPopup: NSView {
    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        shadow = NSShadow()
        layer?.shadowOpacity = 0.18
        layer?.shadowRadius = 4
        layer?.shadowOffset = CGSize(width: 0, height: -1)
        label.lineBreakMode = .byTruncatingHead   // (a narrow sidebar keeps the end, where the typing is)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 24),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ query: String, missed: Bool) {
        let text = NSMutableAttributedString()
        if let glass = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: String(localized: .searchField))?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .medium)) {
            let mark = NSTextAttachment()
            mark.image = glass
            mark.bounds = NSRect(x: 0, y: -1, width: glass.size.width, height: glass.size.height)
            text.append(NSAttributedString(attachment: mark))
            text.append(NSAttributedString(string: " "))
        }
        text.append(NSAttributedString(string: query, attributes: [.font: NSFont.systemFont(ofSize: 12),
                                                                   .foregroundColor: missed ? NSColor.notFound : NSColor.labelColor]))
        label.attributedStringValue = text
        isHidden = false
    }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        NSColor.controlBackgroundColor.setFill()
        box.fill()
        NSColor.labelColor.withAlphaComponent(0.2).setStroke()
        box.lineWidth = 1
        box.stroke()
    }

    // A click on it is not a click on the folder's name under it.
    override func mouseDown(with event: NSEvent) {}
}
