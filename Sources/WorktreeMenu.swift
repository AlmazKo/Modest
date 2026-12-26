import AppKit

/// The branch menu for a repository with more than one working directory.
final class WorktreeMenu: NSViewController {
    static let accent = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.76, green: 0.68, blue: 1, alpha: 1)
            : NSColor(srgbRed: 0.39, green: 0.30, blue: 0.66, alpha: 1)
    }

    enum Choice {
        case folder(URL), files(changed: Bool), history
    }

    private final class List: NSView {
        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }
        var navigate: ((UInt16) -> Bool)?
        override func keyDown(with event: NSEvent) {
            if navigate?(event.keyCode) != true { super.keyDown(with: event) }
        }
    }

    private final class Row: NSButton {
        override var isFlipped: Bool { true }
        var choice: Choice?
        var current = false
        var focused = false { didSet { needsDisplay = true } }
        private var hovering = false { didSet { needsDisplay = true } }

        override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
        override func mouseEntered(with event: NSEvent) { hovering = true }
        override func mouseExited(with event: NSEvent) { hovering = false }
        override func draw(_ dirtyRect: NSRect) {
            if current || focused || (hovering && isEnabled) {
                let opacity = current ? (Popup.isDark(self) ? 0.14 : 0.095) : 0.055
                NSColor.labelColor.withAlphaComponent(opacity).setFill()
                let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7)
                path.fill()
                if focused {
                    NSColor.secondaryLabelColor.setStroke()
                    path.stroke()
                }
            }
        }
    }

    private let entries: [Git.Checkout]
    private let active: Int
    private let changedOnly: Bool
    private let canFilter: Bool
    private var rows = [Row]()
    private var focusIndex: Int?
    var onChoose: ((Choice) -> Void)?

    init(entries: [Git.Checkout], active: Int, width: CGFloat, height: CGFloat, changedOnly: Bool, canFilter: Bool) {
        self.entries = entries
        self.active = active
        self.changedOnly = changedOnly
        self.canFilter = canFilter
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = NSSize(width: max(288, width), height: min(124 + CGFloat(entries.count) * 46, height))
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let size = preferredContentSize
        let box = List(frame: NSRect(origin: .zero, size: size))
        box.navigate = { [weak self] key in self?.navigate(key) ?? false }
        view = box
        let heading = label(String(localized: .gitWorktrees), size: 11.5, weight: .semibold, color: .secondaryLabelColor)
        heading.frame.origin = NSPoint(x: 15, y: 9)
        box.addSubview(heading)
        if let main = entries.first, !main.linked {
            let name = label(main.root.lastPathComponent, size: 11.5, color: .secondaryLabelColor)
            name.frame.size.width = min(name.frame.width, size.width - heading.frame.maxX - 28)
            name.frame.origin = NSPoint(x: size.width - 15 - name.frame.width, y: 9)
            box.addSubview(name)
        }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 28, width: size.width, height: size.height - 124))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        let list = List(frame: NSRect(x: 0, y: 0, width: size.width, height: CGFloat(entries.count) * 46))
        scroll.documentView = list
        box.addSubview(scroll)
        for (index, item) in entries.enumerated() {
            let main = !item.linked
            let caption = main ? String(localized: .gitWorktreeMain) : item.detached ? String(localized: .gitWorktreeDetached) : ""
            let icon = main ? symbol("house") : item.detached ? symbol("circle.dotted") : FileIcon.branch
            let path = (item.root.path as NSString).abbreviatingWithTildeInPath
            let row = add(to: list, y: CGFloat(index) * 46, icon: icon, title: item.name, detail: path, caption: caption,
                          tint: main ? .systemBlue : index == active ? Self.accent : .secondaryLabelColor, current: index == active)
            row.choice = .folder(item.root)
            row.setAccessibilitySelected(index == active)
        }
        list.scrollToVisible(rows[active].frame)
        let rule = NSBox(frame: NSRect(x: 12, y: size.height - 92, width: size.width - 24, height: 1))
        rule.boxType = .separator
        box.addSubview(rule)
        for (i, title) in [String(localized: .gitAllFiles), String(localized: .treeChangedFiles)].enumerated() {
            let selected = changedOnly == (i == 1)
            let row = add(to: box, y: size.height - 86 + CGFloat(i * 27), icon: selected ? symbol("checkmark") : nil, title: title)
            row.choice = .files(changed: i == 1)
            row.isEnabled = !selected && canFilter
            row.setAccessibilitySelected(selected)
        }
        add(to: box, y: size.height - 32, icon: symbol("clock.arrow.circlepath"), title: String(localized: .gitHistoryMenu)).choice = .history
    }

    private func symbol(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)
    }

    private func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.lineBreakMode = .byTruncatingMiddle
        field.maximumNumberOfLines = 1
        field.sizeToFit()
        return field
    }

    @discardableResult
    private func add(to parent: NSView, y: CGFloat, icon: NSImage?, title: String, detail: String? = nil,
                     caption: String = "", tint: NSColor = .secondaryLabelColor, current: Bool = false) -> Row {
        let row = Row(frame: NSRect(x: 5, y: y, width: parent.bounds.width - 10, height: detail == nil ? 27 : 46))
        row.isBordered = false
        row.title = ""
        row.current = current
        row.target = self
        row.action = #selector(pick(_:))
        row.setAccessibilityLabel([title, detail ?? "", caption].filter { !$0.isEmpty }.joined(separator: ", "))
        row.addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow], owner: row))
        let width = row.bounds.width, mid = row.bounds.midY
        if let icon {
            let image = NSImageView(image: icon)
            image.contentTintColor = tint
            image.frame = NSRect(x: 10, y: floor(mid - 8), width: 16, height: 16)
            row.addSubview(image)
        }
        let name = label(title, size: 13, weight: current ? .semibold : .regular)
        name.frame = NSRect(x: 35, y: detail == nil ? floor(mid - 8) : mid - 16, width: width - 46, height: 17)
        if !caption.isEmpty {
            let note = label(caption, size: 11, weight: .medium, color: tint)
            note.frame.origin = NSPoint(x: width - 11 - note.frame.width, y: name.frame.minY + 1)
            name.frame.size.width = note.frame.minX - 42
            row.addSubview(note)
        }
        row.addSubview(name)
        if let detail {
            let path = label(detail, size: 11.5, color: .secondaryLabelColor)
            path.frame = NSRect(x: 35, y: mid + 1, width: width - 46, height: 15)
            row.addSubview(path)
        }
        parent.addSubview(row)
        rows.append(row)
        return row
    }

    func debugMove(_ key: UInt16) {
        if navigate(key), let focusIndex { rows[focusIndex].performClick(nil) }
    }

    private func navigate(_ key: UInt16) -> Bool {
        switch key {
        case 125, 126:
            let delta = key == 125 ? 1 : -1
            var i = focusIndex ?? active
            repeat { i = (i + delta + rows.count) % rows.count } while !rows[i].isEnabled
            if let focusIndex { rows[focusIndex].focused = false }
            focusIndex = i
            rows[i].focused = true
            rows[i].scrollToVisible(rows[i].bounds)
        case 36, 76, 49: pick(rows[focusIndex ?? active])
        case 53: cancelOperation(nil)
        default: return false
        }
        return true
    }

    override func cancelOperation(_ sender: Any?) { view.window?.cancelOperation(sender) }

    @objc private func pick(_ row: Row) {
        if let choice = row.choice { onChoose?(choice) }
    }
}
