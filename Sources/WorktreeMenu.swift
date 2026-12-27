import AppKit

/// The branch menu for a repository with more than one working directory.
final class WorktreeMenu: NSViewController {
    static let accent = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.76, green: 0.68, blue: 1, alpha: 1)
            : NSColor(srgbRed: 0.39, green: 0.30, blue: 0.66, alpha: 1)
    }

    private static let secondary = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return NSColor(srgbRed: dark ? 0.68 : 0.40, green: dark ? 0.69 : 0.41, blue: dark ? 0.71 : 0.43, alpha: 1)
    }

    enum Choice {
        case folder(URL), files(changed: Bool), history
    }

    private final class List: NSView {
        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }
        var navigate: ((UInt16) -> Bool)?
        var childCount = 0

        override func draw(_ dirtyRect: NSRect) {
            guard childCount > 0 else { return }
            let hair = 1 / (window?.backingScaleFactor ?? 2)
            let x: CGFloat = 23
            NSColor.labelColor.withAlphaComponent(0.18).setFill()
            for i in 1...childCount {
                let top = CGFloat(i) * rowHeight
                let height = i == childCount ? 15 : rowHeight
                NSRect(x: x, y: top, width: hair, height: height).fill()
                NSRect(x: x, y: top + 15, width: TreeIcon.indent - 10, height: hair).fill()
            }
        }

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

    private static let rowHeight: CGFloat = 46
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
        preferredContentSize = NSSize(width: max(288, width), height: min(124 + CGFloat(entries.count) * Self.rowHeight, height))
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
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 28, width: size.width, height: size.height - 124))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        let list = List(frame: NSRect(x: 0, y: 0, width: size.width, height: CGFloat(entries.count) * Self.rowHeight))
        // Linked worktrees are siblings. A bare repository may have no primary directory.
        if entries.first?.linked == false { list.childCount = entries.count - 1 }
        scroll.documentView = list
        box.addSubview(scroll)
        let base = Self.baseDirectory(entries)
        let names = Dictionary(grouping: entries, by: { $0.root.lastPathComponent })
        for (index, item) in entries.enumerated() {
            let main = !item.linked
            let indent = list.childCount > 0 && !main ? TreeIcon.indent : 0
            let repeated = (names[item.root.lastPathComponent]?.count ?? 0) > 1
            let current = index == active, width = size.width - 58
            let directory = label("", size: 11.5)
            directory.attributedStringValue = Self.directoryTitle(item.root, relativeTo: base, repeated: repeated,
                                                                 width: width, secondaryLine: !item.detached)
            let reference = item.detached ? String(localized: .gitWorktreeDetached) + " · " + item.name : item.name
            let ref = label(reference, size: 11.5, color: Self.secondary)
            if !item.detached { ref.attributedStringValue = Self.branchTitle(reference, width: width) }
            // Detached checkouts have no branch to distinguish them, so lead with the directory.
            let icon = main ? (item.detached ? FileIcon.primaryWorktree : FileIcon.branch) : nil
            let detailIcon = main ? (item.detached ? FileIcon.commit : FileIcon.primaryWorktree) : nil
            let row = add(to: list, y: CGFloat(index) * Self.rowHeight, icon: icon, name: item.detached ? directory : ref,
                          detail: item.detached ? ref : directory, detailIcon: detailIcon, current: current, indent: indent)
            let labels = item.detached ? [item.root.path, reference] : [reference, item.root.path]
            row.setAccessibilityLabel((labels + (main ? [String(localized: .gitWorktreeMain)] : [])).joined(separator: ", "))
            row.choice = .folder(item.root)
            row.setAccessibilitySelected(index == active)
        }
        list.scrollToVisible(rows[active].frame)
        let rule = NSBox(frame: NSRect(x: 12, y: size.height - 92, width: size.width - 24, height: 1))
        rule.boxType = .separator
        box.addSubview(rule)
        for (i, title) in [String(localized: .gitAllFiles), String(localized: .treeChangedFiles)].enumerated() {
            let selected = changedOnly == (i == 1)
            let row = add(to: box, y: size.height - 86 + CGFloat(i * 27), icon: selected ? FileIcon.check : nil, name: label(title, size: 13))
            row.choice = .files(changed: i == 1)
            row.isEnabled = !selected && canFilter
            row.setAccessibilitySelected(selected)
        }
        add(to: box, y: size.height - 32, icon: FileIcon.history, name: label(String(localized: .gitHistoryMenu), size: 13)).choice = .history
    }

    static func baseDirectory(_ entries: [Git.Checkout]) -> URL {
        var base = entries[0].root.deletingLastPathComponent()
        // Only a list without a primary checkout needs a common ancestor.
        if !entries[0].linked { return base }
        for item in entries.dropFirst() {
            let parent = item.root.deletingLastPathComponent().pathComponents
            while !parent.starts(with: base.pathComponents) { base.deleteLastPathComponent() }
        }
        return base
    }

    static func branchTitle(_ branch: String, width: CGFloat) -> NSAttributedString {
        let title = NSMutableAttributedString(string: branch, attributes: [
            .font: NSFont.systemFont(ofSize: 12.5),
            .foregroundColor: NSColor.labelColor
        ])
        if let slash = branch.lastIndex(of: "/") {
            let prefix = NSRange(branch.startIndex...slash, in: branch)
            title.addAttributes([.font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: secondary], range: prefix)
            if title.size().width > width { title.replaceCharacters(in: prefix, with: "…/") }
        }
        return title
    }

    // Keep the distinguishing parent legible when several directories have the repository's name.
    static func directoryTitle(_ root: URL, relativeTo base: URL, repeated: Bool, width: CGFloat,
                               secondaryLine: Bool = false) -> NSAttributedString {
        let path = root.pathComponents, parent = base.pathComponents
        let shared = zip(path, parent).prefix { $0 == $1 }.count
        let up = parent.count - shared
        let parts = Array(path.dropFirst(shared))
        let focus = max(0, parts.count - (repeated ? 2 : 1))
        let context = NSFont.systemFont(ofSize: 11.5)
        let key = secondaryLine ? context : NSFont.systemFont(ofSize: 12.5)
        func title(from start: Int) -> NSAttributedString {
            let text = NSMutableAttributedString()
            func append(_ value: String, primary: Bool = false) {
                text.append(NSAttributedString(string: value, attributes: [
                    .foregroundColor: primary && !secondaryLine ? NSColor.labelColor : secondary,
                    .font: primary ? key : context
                ]))
            }
            if parts.isEmpty {
                append(up == 0 ? "." : String(repeating: "../", count: up - 1) + "..", primary: true)
                return text
            }
            if up > 0 { append(String(repeating: "../", count: up)) }
            if start > 0 { append("…") }
            for i in start..<parts.count {
                if i > 0 { append("/") }
                append(parts[i], primary: i == focus)
            }
            return text
        }
        var start = 0, text = title(from: 0)
        while text.size().width > width && start < focus {
            start += 1
            text = title(from: start)
        }
        return text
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
    private func add(to parent: NSView, y: CGFloat, icon: NSImage?, name: NSTextField,
                     detail: NSTextField? = nil, detailIcon: NSImage? = nil, current: Bool = false, indent: CGFloat = 0) -> Row {
        let row = Row(frame: NSRect(x: 5 + indent, y: y, width: parent.bounds.width - 10 - indent, height: detail == nil ? 27 : Self.rowHeight))
        row.isBordered = false
        row.title = ""
        row.current = current
        row.target = self
        row.action = #selector(pick(_:))
        row.setAccessibilityLabel(name.stringValue)
        row.addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow], owner: row))
        // The tree guides occupy the icon column, keeping both lines aligned with the root.
        let x = 33 - indent, width = row.bounds.width - x - 10, mid = row.bounds.midY
        if let icon {
            let image = NSImageView(image: icon)
            image.contentTintColor = detail == nil ? .secondaryLabelColor : .controlAccentColor
            image.frame = NSRect(x: 10, y: detail == nil ? floor(mid - 8) : mid - 16, width: 16, height: 16)
            row.addSubview(image)
        }
        name.frame = NSRect(x: x, y: detail == nil ? floor(mid - 8) : mid - 17, width: width, height: 18)
        row.addSubview(name)
        if let detailIcon {
            let image = NSImageView(image: detailIcon)
            image.contentTintColor = .secondaryLabelColor
            image.frame = NSRect(x: 11, y: mid + 2, width: 14, height: 14)
            row.addSubview(image)
        }
        if let detail {
            detail.frame = NSRect(x: x, y: mid + 1, width: width, height: 15)
            row.addSubview(detail)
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
