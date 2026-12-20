import AppKit

enum TreeIcon {
    static let width: CGFloat = 16, gap: CGFloat = 3
    static let indent = width + gap
    static let disclosure = width + 2 * gap
}

/// Shared by the file sidebar, Git review and the Markdown heading list.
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
