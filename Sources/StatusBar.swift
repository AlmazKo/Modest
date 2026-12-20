import AppKit

/// A one-pixel divider above the status bar and review controls.
class BottomBar: NSView {
    private let rule = NSBox()
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        rule.boxType = .custom
        rule.borderWidth = 0
        rule.fillColor = .separatorColor
        addSubview(rule)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let hair = 1 / (window?.backingScaleFactor ?? 2)
        rule.frame = NSRect(x: 0, y: 0, width: bounds.width, height: hair)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }
}

/// The thin strip along the window's bottom, as IDEA's status bar: at its right end where the caret is and what
/// the file is written in. Off unless switched on (View > Status Bar). Its items are buttons, as IDEA's widgets
/// are: the position asks for a line to go to, the encoding offers to reopen or convert the file.
final class StatusBar: BottomBar {
    static let height: CGFloat = 22

    let position = StatusBar.item(), encoding = StatusBar.item()
    private let total = StatusBar.item()     // how much there is: the file's lines, a table's rows and columns
    private let warning = StatusBar.item()   // what is wrong with the file: read-only, and why

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        autoresizesSubviews = false
        for b in [warning, total, position, encoding] { addSubview(b) }
    }

    required init?(coder: NSCoder) { fatalError() }

    private static func item() -> NSButton {
        let b = NSButton(title: "", target: nil, action: nil)
        b.isBordered = false
        b.setButtonType(.momentaryChange)
        b.isHidden = true
        return b
    }

    /// Sets what the items say; empty hides one. Only what changed is set again: the caret moving comes here.
    func show(total t: String, position p: String, encoding e: String, warning w: String?) {
        var changed = false
        func set(_ b: NSButton, _ text: String, _ color: NSColor) {
            guard b.title != text || b.isHidden != text.isEmpty else { return }
            b.attributedTitle = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: color])
            b.isHidden = text.isEmpty
            changed = true
        }
        set(total, t, .secondaryLabelColor)
        set(position, p, .secondaryLabelColor)
        set(encoding, e, .secondaryLabelColor)
        set(warning, w ?? "", .systemOrange)
        if changed { arrange() }
    }

    /// The summary for the debug dump: the items shown, left to right.
    var summary: String { [warning, total, position, encoding].filter { !$0.isHidden }.map(\.title).joined(separator: " | ") }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        arrange()
    }

    /// Right to left from the right end, IDEA's order: the position, then the encoding last; how much there is, before them.
    private func arrange() {
        var x = bounds.width - 10
        for b in [encoding, position, total, warning] where !b.isHidden {
            let size = b.cell?.cellSize ?? b.intrinsicContentSize
            x -= ceil(size.width)
            b.frame = NSRect(x: x, y: floor((bounds.height - size.height) / 2), width: ceil(size.width), height: size.height)
            x -= 12
        }
    }
}
