import AppKit

/// Editing values does not imply permission to change rows or the schema.
/// The grid owns the interaction. The source maps visible rows to records
/// and applies each operation as one undoable change.
@MainActor protocol GridEditing: GridSource {
    var writable: Bool { get }
    func value(at cell: GridCell) -> String
    func set(row: Int, column: Int, to value: String)
    func fillSelection(with value: String)
    func step(back: Bool)
    func paste()
}

@MainActor protocol GridRowEditing: GridEditing {
    func duplicate()
    func delete(rows: IndexSet)
    func moveRows(_ by: Int)
    func insertRow(below: Bool)
}

@MainActor protocol GridColumnEditing: GridEditing {
    var canRenameColumns: Bool { get }
    func retitle(column: Int, to name: String)
    func insertColumn(at index: Int)
    func deleteColumn(_ index: Int)
}

extension GridEditing {
    func openCell(_ cell: GridCell) { edit(cell) }
    func endEditing(commit: Bool) { canvas.endEditing(commit: commit) }

    func clear() {
        guard rowCount > 0 else { return }
        fillSelection(with: "")
    }

    /// A field over the cell, in the cell's own font: `typed` replaces what the cell holds, nil is to change it.
    /// (The field is AppKit's and lives for the seconds the typing takes; what stays on screen is ours.)
    func edit(_ c: GridCell, typed: String? = nil) {
        guard rowCount > 0, writable else { NSSound.beep(); return }
        if let typed, c == head, anchor != head {
            endEditing(commit: true)
            let active = inSight(head, from: head.column)
            canvas.reveal(active)
            canvas.open(active, text: typed, caretAtEnd: true)
            return
        }
        select(c)
        canvas.open(head, text: typed ?? value(at: head), caretAtEnd: typed != nil)
    }
}

extension GridColumnEditing {
    func rename(column: Int) {
        guard canRenameColumns, writable, titles.indices.contains(column), !hiddenColumns.contains(column) else { NSSound.beep(); return }
        endEditing(commit: true)
        canvas.reveal(GridCell(row: head.row, column: column))
        canvas.open(GridCell(row: -1, column: column), text: titles[column], caretAtEnd: false)
    }
}

extension GridRowEditing {
    /// Keyboard deletion asks first. The explicit menu command deletes directly.
    func deleteChosen() {
        guard rowCount > 0, writable, canvas.window != nil else { NSSound.beep(); return }
        endEditing(commit: true)
        let rows = IndexSet(integersIn: chosen.rows)
        canvas.reveal(head)
        Popup.Question.ask(String(localized: .sheetDeleteRowsQuestion(rows.count)), confirm: String(localized: .actionDelete), destructive: true,
                           under: canvas.band(rows: chosen.rows), of: canvas) { [weak self] in self?.delete(rows: rows) }
    }
}

extension GridCanvas: NSTextFieldDelegate {
    var editingCell: GridCell? { editSession?.cell }
    var pendingFill: String? {
        guard let session = editSession, session.cell.row >= 0, let source, source.anchor != source.head else { return nil }
        return session.field.stringValue
    }

    fileprivate func open(_ cell: GridCell, text: String, caretAtEnd: Bool) {
        let f = NSTextField(frame: frame(of: cell))
        f.font = font
        f.isBordered = false
        f.focusRingType = .none
        f.drawsBackground = false   // the canvas clears the cell under it
        f.textColor = ink
        f.cell?.usesSingleLineMode = true
        f.cell?.isScrollable = true
        f.stringValue = text
        f.delegate = self
        addSubview(f)
        editSession = (cell, f)
        window?.makeFirstResponder(f)
        if caretAtEnd { f.currentEditor()?.selectedRange = NSRange(location: (f.stringValue as NSString).length, length: 0) }
        redraw()
    }

    func controlTextDidChange(_ notification: Notification) {
        if pendingFill != nil { redraw() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        endEditing(commit: false)
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let cell = editingCell else { return }
        let how = (notification.userInfo?["NSTextMovement"] as? Int).flatMap(NSTextMovement.init)
        endEditing(commit: true)
        guard cell.row >= 0 else { return }
        switch how {   // Return goes on down the column, Tab along the row
        case .return: source?.select(GridCell(row: cell.row + 1, column: cell.column))
        case .tab: source?.select(GridCell(row: cell.row, column: cell.column + 1))
        case .backtab: source?.select(GridCell(row: cell.row, column: cell.column - 1))
        default: break
        }
    }

    func endEditing(commit: Bool) {
        guard let (cell, f) = editSession else { return }
        editSession = nil
        if let finish = afterEditing {
            afterEditing = nil
            DispatchQueue.main.async { finish() }
        }
        let text = f.stringValue
        f.delegate = nil
        let had = f.currentEditor() != nil
        f.removeFromSuperview()
        if commit, let target = source as? any GridEditing, target.writable {
            if cell.row < 0 { (target as? any GridColumnEditing)?.retitle(column: cell.column, to: text) }
            else if target.anchor != target.head { target.fillSelection(with: text) }
            else { target.set(row: cell.row, column: cell.column, to: text) }
        }
        if had { window?.makeFirstResponder(self) }
        redraw()
    }

    func addColumnEdits(to menu: NSMenu, column: Int) {
        guard let target = source as? any GridColumnEditing else { return }
        func add(_ title: String, _ action: Selector, enabled: Bool = true) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.tag = column
            item.isEnabled = target.writable && enabled
        }
        add(String(localized: .sheetRenameColumn), #selector(menuRename(_:)), enabled: target.canRenameColumns)
        add(String(localized: .sheetInsertColumnLeft), #selector(menuInsertLeft(_:)))
        add(String(localized: .sheetInsertColumnRight), #selector(menuInsertRight(_:)))
        add(String(localized: .sheetDeleteColumn), #selector(menuDeleteColumn(_:)), enabled: target.columns > 1)
        menu.addItem(.separator())
    }

    @objc private func menuRename(_ item: NSMenuItem) { (source as? any GridColumnEditing)?.rename(column: item.tag) }
    @objc private func menuInsertLeft(_ item: NSMenuItem) { (source as? any GridColumnEditing)?.insertColumn(at: item.tag) }
    @objc private func menuInsertRight(_ item: NSMenuItem) { (source as? any GridColumnEditing)?.insertColumn(at: item.tag + 1) }
    @objc private func menuDeleteColumn(_ item: NSMenuItem) { (source as? any GridColumnEditing)?.deleteColumn(item.tag) }

    func addRowEdits(to menu: NSMenu) {
        guard let target = source as? any GridRowEditing else { return }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        func add(_ title: String, _ action: Selector) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = target.writable
        }
        add(String(localized: .sheetAddRowAbove), #selector(startNewLineBefore(_:)))
        add(String(localized: .sheetAddRowBelow), #selector(startNewLine(_:)))
        menu.addItem(.separator())
        add(String(localized: .sheetDeleteRows), #selector(deleteRows))
    }

    @objc private func deleteRows() {
        guard let target = source as? any GridRowEditing, target.writable else { return }
        target.delete(rows: IndexSet(integersIn: target.chosen.rows))
    }
}
