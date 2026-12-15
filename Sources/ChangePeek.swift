import AppKit

extension NSColor {
    /// A colour as the renderer packs it: R in the low byte, alpha in the high one.
    convenience init(packed c: UInt32) {
        self.init(srgbRed: CGFloat(c & 0xFF) / 255, green: CGFloat(c >> 8 & 0xFF) / 255, blue: CGFloat(c >> 16 & 0xFF) / 255, alpha: CGFloat(c >> 24) / 255)
    }
}

/// What differs inside a changed run of lines, word by word, so that a line with one word replaced shows the word.
enum WordDiff {
    private struct Token { var line: Int, range: Range<Int>, text: ArraySlice<UInt16>, blank: Bool }

    private static func tokens(_ lines: Slice<TextLines>) -> [Token] {
        var out = [Token]()
        for (n, l) in lines.enumerated() {
            var i = 0
            while i < l.count {
                var j = i + 1
                let word = isWordUnit(l[i]), blank = l[i] == 32 || l[i] == 9
                if word { while j < l.count && isWordUnit(l[j]) { j += 1 } }
                if blank { while j < l.count && (l[j] == 32 || l[j] == 9) { j += 1 } }
                out.append(Token(line: n, range: i..<j, text: l[i..<j], blank: blank))
                i = j
            }
        }
        return out
    }

    /// Per line of each side, the columns that have no counterpart on the other. Empty for runs too long to compare
    /// in a click's time, and for a side that is all new (nothing in it is "the changed part").
    static func fragments(old: Slice<TextLines>, new: Slice<TextLines>) -> (old: [[Range<Int>]], new: [[Range<Int>]]) {
        var outOld = [[Range<Int>]](repeating: [], count: old.count), outNew = [[Range<Int>]](repeating: [], count: new.count)
        let a = tokens(old), b = tokens(new)
        guard !a.isEmpty, !b.isEmpty, a.count * b.count <= 400_000 else { return (outOld, outNew) }
        // The longest common run of tokens, by the table: these are a few lines, not the file.
        let w = b.count + 1
        var table = [Int32](repeating: 0, count: (a.count + 1) * w)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                table[i * w + j] = a[i].text == b[j].text ? table[(i + 1) * w + j + 1] + 1 : max(table[(i + 1) * w + j], table[i * w + j + 1])
            }
        }
        func add(_ t: Token, _ out: inout [[Range<Int>]]) {
            guard !t.blank else { return }
            if let last = out[t.line].last, last.upperBound == t.range.lowerBound { out[t.line][out[t.line].count - 1] = last.lowerBound..<t.range.upperBound } else { out[t.line].append(t.range) }
        }
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, j < b.count, a[i].text == b[j].text { i += 1; j += 1 }
            else if j == b.count || (i < a.count && table[(i + 1) * w + j] >= table[i * w + j + 1]) { add(a[i], &outOld); i += 1 }
            else { add(b[j], &outNew); j += 1 }
        }
        return (outOld, outNew)
    }
}

/// What a click on a change mark opens, as IDEA does: over the text, a small bar of actions and under it the
/// lines as they were committed, the parts that differ tinted. The bar is AppKit's; the lines are an editor.
final class ChangePeek: NSView {
    enum Action { case previous, next, rollback, copy }
    var onAction: ((Action) -> Void)?

    static let bar: CGFloat = 26, most = 20   // the lines shown at most; the rest are counted
    private let old: [String], hiddenLines: Int
    private let ink: NSColor, page: NSColor, wash: NSColor
    private let noteHeight: CGFloat = 18

    /// `text`: the editor showing the old lines (nil: there were none — the lines are new).
    init(text: NSView?, lines: Slice<TextLines>, theme: Theme) {
        old = lines.map { String(decoding: $0, as: UTF16.self) }
        hiddenLines = max(0, lines.count - ChangePeek.most)
        ink = NSColor(packed: theme.fg)
        page = NSColor(packed: theme.bg)
        wash = theme.background.blended(withFraction: 0.10, of: NSColor(packed: theme.modified).usingColorSpace(.sRGB)!) ?? theme.background   // the excerpt's own ground
        let inner = text?.frame.size ?? .zero
        let size = NSSize(width: max(inner.width + 2, 130), height: ChangePeek.bar + (text == nil ? 0 : inner.height + 3) + (hiddenLines > 0 ? noteHeight : 0))
        super.init(frame: NSRect(origin: .zero, size: size))
        wantsLayer = true
        Popup.shade(self, raised: false)
        var x: CGFloat = 4
        for (symbol, tip, action) in [("chevron.up", String(localized: .commandPreviousChange), Action.previous), ("chevron.down", String(localized: .commandNextChange), .next),
                                      ("arrow.uturn.backward", String(localized: .changeRollbackLines), .rollback), ("doc.on.doc", String(localized: .actionCopy), .copy)] {
            let button = PeekButton(symbol: symbol, tip: tip) { [weak self] in self?.onAction?(action) }
            button.frame = NSRect(x: x, y: 2, width: 24, height: 22)
            button.isEnabled = action != .copy || !lines.isEmpty
            addSubview(button)
            x += action == .next ? 32 : 26
        }
        if let text {
            // Inside the frame's hairline; under it a strip of the same ground carries the frame's round corners.
            let clip = NSView(frame: NSRect(x: 1, y: ChangePeek.bar, width: size.width - 2, height: inner.height))
            clip.wantsLayer = true
            clip.clipsToBounds = true   // AppKit sets the layer's masksToBounds from this, and leaves it off
            clip.layer?.masksToBounds = true
            if hiddenLines == 0 {   // the lines are drawn by Metal, square: left so, they stand out past the frame's round corners
                clip.frame.size.height += 2
                clip.layer?.cornerRadius = Popup.radius - 1
                clip.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]   // the bottom ones, as AppKit lays the layer
                clip.layer?.backgroundColor = wash.cgColor
            }
            text.frame = NSRect(origin: .zero, size: NSSize(width: size.width - 2, height: inner.height))
            clip.addSubview(text)
            addSubview(clip)
        }
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    /// Debug: what the peek holds.
    var summary: String { old.prefix(ChangePeek.most).joined(separator: "⏎") + (hiddenLines > 0 ? " +\(hiddenLines)" : "") }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Popup.radius, yRadius: Popup.radius)
        page.setFill()
        box.fill()
        if bounds.height > ChangePeek.bar {
            NSGraphicsContext.saveGraphicsState()
            box.addClip()
            wash.setFill()
            NSRect(x: 0, y: ChangePeek.bar, width: bounds.width, height: bounds.height - ChangePeek.bar).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        if hiddenLines > 0 {
            let note = String(localized: .changeHiddenLines(hiddenLines))
            (note as NSString).draw(at: NSPoint(x: 8, y: bounds.height - noteHeight + 1),
                                    withAttributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: ink.withAlphaComponent(0.5)])
        }
        Popup.edge(for: self).setStroke()
        box.lineWidth = 1
        box.stroke()
    }

    // A click on the peek is the peek's: it does not move the caret under it.
    override func mouseDown(with event: NSEvent) {}
}

private final class PeekButton: NSButton {
    private let run: () -> Void

    init(symbol: String, tip: String, run: @escaping () -> Void) {
        self.run = run
        super.init(frame: .zero)
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .medium))
        isBordered = false
        bezelStyle = .accessoryBarAction
        title = ""
        toolTip = tip
        target = self
        action = #selector(pressed)
        setAccessibilityLabel(tip)
    }

    required init?(coder: NSCoder) { fatalError() }
    @objc private func pressed() { run() }
    override var acceptsFirstResponder: Bool { false }   // the editor keeps the keys
}
