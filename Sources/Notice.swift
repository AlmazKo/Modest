import AppKit

/// Shown in place of the editor for a file that cannot be opened as text: its icon and name, why not,
/// and what can be done with it instead.
final class NoticeView: NSView {
    let url: URL
    let reason: String

    init(url: URL, reason: String) {
        self.url = url
        self.reason = reason
        super.init(frame: .zero)
        wantsLayer = true

        let icon = NSImageView(image: NSWorkspace.shared.icon(forFile: url.path))
        icon.imageScaling = .scaleProportionallyUpOrDown
        let name = NSTextField(labelWithString: url.lastPathComponent)
        name.font = .systemFont(ofSize: 15, weight: .semibold)
        name.lineBreakMode = .byTruncatingMiddle
        let why = NSTextField(wrappingLabelWithString: reason)
        why.textColor = .secondaryLabelColor
        why.alignment = .center
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 }
        let detail = NSTextField(labelWithString: size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "")
        detail.textColor = .tertiaryLabelColor
        detail.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)

        let reveal = NSButton(title: String(localized: .commandRevealInFinder), target: self, action: #selector(revealInFinder))
        let open = NSButton(title: String(localized: .welcomeOpenInDefaultApp), target: self, action: #selector(openElsewhere))
        let buttons = NSStackView(views: [reveal, open])
        buttons.spacing = 8

        let stack = NSStackView(views: [icon, name, why, detail, buttons])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        stack.setCustomSpacing(12, after: icon)
        stack.setCustomSpacing(16, after: detail)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 64),
            icon.heightAnchor.constraint(equalToConstant: 64),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -20),
            stack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -48),
            why.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    // The editor's own background, so the notice reads as the editor saying it.
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        layer?.backgroundColor = Theme.named(Settings.themeFamily, dark: dark).background.cgColor
    }

    @objc private func revealInFinder() { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    @objc private func openElsewhere() { NSWorkspace.shared.open(url) }
}

/// Shown in place of the editor while no file is open: a folder was opened and nothing chosen in it yet, or
/// every tab was closed. A document is not made up to fill the space — File > New makes one.
final class VacantView: NSView {
    let text: String

    init(text: String) {
        self.text = text
        super.init(frame: .zero)
        wantsLayer = true
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 15)
        label.textColor = .tertiaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -20),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        layer?.backgroundColor = Theme.named(Settings.themeFamily, dark: dark).background.cgColor
    }
}

/// Shown in place of the editor while neither a folder nor a file is open: Open… and what was opened lately,
/// folders on the left and files on the right, as File > Open Recent lists them. All of it comes from the state
/// already in memory: nothing on disk is looked at to draw it, not even whether the items are still there.
final class WelcomeView: NSView {
    struct Recent: Equatable { var folders: [String], files: [String] }
    let recent: Recent
    private let open: (URL) -> Void
    private var buttons = [NSButton]()   // Open… and New File, side by side
    private let folderHeader = WelcomeView.header(String(localized: .welcomeFolders)), fileHeader = WelcomeView.header(String(localized: .welcomeFiles))
    private var folderRows = [RecentRow](), fileRows = [RecentRow]()
    private let rowHeight: CGFloat = 24

    init(recent: Recent, open: @escaping (URL) -> Void) {
        self.recent = recent
        self.open = open
        super.init(frame: .zero)
        wantsLayer = true
        // At launch this is the window's first frame: it goes out with the page's colour alone, and the button and
        // the lists (some 10 ms of controls made for the first time) come straight after it, as the toolbar does.
        DispatchQueue.main.async { [weak self] in self?.populate() }
    }

    private func populate() {
        // The system's own buttons; the shortcuts are the keymap's, whatever they have been changed to.
        func button(_ name: String, _ command: Command) -> NSButton {
            let button = NSButton(title: name, target: nil, action: command.selector)
            button.controlSize = .large
            button.identifier = NSUserInterfaceItemIdentifier(name)   // (its title carries the shortcut too)
            if let key = Keymap.current[command]?.display {
                let title = NSMutableAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.labelColor])
                title.append(NSAttributedString(string: "   " + key, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]))
                button.attributedTitle = title
            }
            return button
        }
        buttons = [button(String(localized: .actionOpen), .openFile), button(String(localized: .menuNewFile), .newFile)]
        folderRows = recent.folders.map { RecentRow(path: $0, folder: true, open: open) }
        fileRows = recent.files.map { RecentRow(path: $0, folder: false, open: open) }
        buttons.forEach(addSubview)
        if !folderRows.isEmpty { addSubview(folderHeader) }
        if !fileRows.isEmpty { addSubview(fileHeader) }
        for row in folderRows + fileRows { addSubview(row) }
        needsLayout = true
    }

    required init?(coder: NSCoder) { fatalError() }

    private static func header(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.textColor = .secondaryLabelColor
        return label
    }

    override var isFlipped: Bool { true }

    /// Open… over the lists, the whole a little above the middle; the files' column is the wider, their paths are longer.
    override func layout() {
        super.layout()
        guard !buttons.isEmpty else { return }
        buttons.forEach { $0.sizeToFit() }
        let both = !folderRows.isEmpty && !fileRows.isEmpty
        let rows = max(folderRows.count, fileRows.count)
        let lists: CGFloat = rows == 0 ? 0 : 22 + 22 + CGFloat(rows) * rowHeight   // the gap under the buttons, the header
        let high = buttons.map(\.frame.height).max() ?? 0, spacing: CGFloat = 10
        var y = max(24, floor((bounds.height - high - lists) * (rows == 0 ? 0.5 : 0.4)) - (rows == 0 ? 20 : 0))
        var x = floor((bounds.width - buttons.map(\.frame.width).reduce(0, +) - spacing * CGFloat(buttons.count - 1)) / 2)
        for button in buttons {
            button.setFrameOrigin(NSPoint(x: x, y: y))
            x += button.frame.width + spacing
        }
        guard rows > 0 else { return }
        y += high + 22
        let width = max(200, min(bounds.width - 48, both ? 760 : 440)), gap: CGFloat = 28
        let left = floor((bounds.width - width) / 2)
        let folderWidth = both ? floor((width - gap) / 2.25) : width
        func place(_ header: NSTextField, _ list: [RecentRow], x: CGFloat, width: CGFloat) {
            header.sizeToFit()
            header.setFrameOrigin(NSPoint(x: x + 2, y: y))
            for (i, row) in list.enumerated() { row.frame = NSRect(x: x - 6, y: y + 22 + CGFloat(i) * rowHeight, width: width + 6, height: rowHeight) }
        }
        if !folderRows.isEmpty { place(folderHeader, folderRows, x: left, width: folderWidth) }
        if !fileRows.isEmpty { place(fileHeader, fileRows, x: both ? left + folderWidth + gap : left, width: both ? width - folderWidth - gap : width) }
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        layer?.backgroundColor = Theme.named(Settings.themeFamily, dark: dark).background.cgColor
    }

    /// Debug: the lists as shown, and a click on the n-th row (folders first, from 1).
    var summary: String { "folders: " + folderRows.map(\.summary).joined(separator: ", ") + " | files: " + fileRows.map(\.summary).joined(separator: ", ") }
    func debugClick(_ n: Int) { let all = folderRows + fileRows; if all.indices.contains(n - 1) { all[n - 1].click() } }
    /// Debug: presses the button of that title ("New File"), as a click does.
    func debugPress(_ title: String) { buttons.first { $0.identifier?.rawValue == title }?.performClick(nil) }
}

/// One line of the recent lists: the icon the tree gives it, the name, and where it is, dimmer. Under the pointer
/// the line is lit; a click opens it.
private final class RecentRow: NSView {
    private let url: URL
    private let open: (URL) -> Void
    private let icon = NSImageView(), name = NSTextField(labelWithString: ""), place = NSTextField(labelWithString: "")
    private var hovering = false { didSet { needsDisplay = true } }

    init(path: String, folder: Bool, open: @escaping (URL) -> Void) {
        url = URL(fileURLWithPath: path, isDirectory: folder)   // (said outright: without it URL asks the disk which it is)
        self.open = open
        super.init(frame: .zero)
        let look = folder ? nil : FileIcon.look(for: url)   // by the name alone
        icon.image = folder ? FileIcon.folder : look?.image ?? FileIcon.document
        icon.contentTintColor = folder ? FileIcon.folderTint : look?.tint ?? .secondaryLabelColor
        let home = NSHomeDirectory(), parent = (path as NSString).deletingLastPathComponent
        name.stringValue = url.lastPathComponent
        name.font = .systemFont(ofSize: 13, weight: .medium)
        name.lineBreakMode = .byTruncatingMiddle
        place.stringValue = parent == home ? "~" : parent.hasPrefix(home + "/") ? "~" + parent.dropFirst(home.count) : parent
        place.font = .systemFont(ofSize: 11)
        place.textColor = .secondaryLabelColor
        place.lineBreakMode = .byTruncatingHead   // the folder it is in is what tells two of a name apart
        toolTip = path
        for v in [icon, name, place] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    var summary: String { url.lastPathComponent }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 8, y: floor((bounds.height - 16) / 2), width: 16, height: 16)
        // The name whole while the place keeps at least a part of itself; then the name gives way, in its middle.
        // (The cell's size, rounded up: a label's intrinsic width leaves out its insets, and at it the label truncates.)
        let room = max(0, bounds.width - 39), gap: CGFloat = 4
        let wanted = name.cell?.cellSize ?? .zero, spot = place.cell?.cellSize ?? .zero
        let nameWidth = max(0, min(ceil(wanted.width), room - gap - min(ceil(spot.width), 90)))
        name.frame = NSRect(x: 31, y: floor((bounds.height - wanted.height) / 2), width: nameWidth, height: wanted.height)
        let x = 31 + nameWidth + gap
        place.frame = NSRect(x: x, y: floor((bounds.height - spot.height) / 2) + 1, width: max(0, 31 + room - x), height: spot.height)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        guard hovering else { return }
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { click() }
    }
    func click() { open(url) }
}
