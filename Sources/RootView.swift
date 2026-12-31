import AppKit

/// The window's content. Until the toolbar is attached (after the first frame — building it costs a third
/// of the launch) the editor sits `topInset` lower, exactly where the taller title bar will leave it.
final class RootView: NSView {
    /// The editor of the tab on screen.
    var editor: EditorView {
        didSet {
            guard editor !== oldValue else { return }
            oldValue.removeFromSuperview()
            move = nil
            addSubview(editor, positioned: .below, relativeTo: bar)
            editor.isHidden = review != nil || notice != nil || table != nil
            arrange()
        }
    }
    /// A review covers the current tab without changing its document, cursor or scroll position.
    var review: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let review {
                review.wantsLayer = true
                addSubview(review)
                tint()
            }
            for view in [table, notice, noticeField, status] { view?.isHidden = review != nil }
            editor.isHidden = review != nil || notice != nil || table != nil
            arrange()
        }
    }
    var topInset: CGFloat = 0 { didSet { arrange() } }
    let moveLabel = NSTextField(labelWithString: "")
    var move: Git.Move? {
        didSet {
            guard move != oldValue else { return }
            if move != nil {
                updateMoveLabel()
                moveLabel.lineBreakMode = .byTruncatingMiddle
                moveLabel.maximumNumberOfLines = 1
                addSubview(moveLabel)
            } else {
                moveLabel.removeFromSuperview()
            }
            arrange()
        }
    }

    func updateMoveLabel() {
        guard let move else { return }
        let caption = move.inferred ? String(localized: .gitPossibleMove) : String(localized: .gitMoved)
        let text = NSMutableAttributedString(string: caption + "   ", attributes: [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .medium), .foregroundColor: GitColors.moved
        ])
        func append(_ value: String, _ color: NSColor) {
            text.append(NSAttributedString(string: value.replacingOccurrences(of: "\n", with: "⏎"), attributes: [
                .font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: color
            ]))
        }
        append(move.from + "  →  ", .secondaryLabelColor)
        append(move.to, .labelColor)
        if editor.unchangedFromHead { append("   ·   " + String(localized: .gitNoText), .secondaryLabelColor) }
        moveLabel.attributedStringValue = text
    }

    /// The find strip: under the toolbar, on the same blurred bar, which grows to hold it.
    var strip: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let strip { addSubview(strip) }
            arrange()
        }
    }
    /// A preview's input stays in the toolbar strip while the canvas scrolls underneath.
    var noticeField: NSTextField? {
        didSet {
            guard oldValue !== noticeField else { return }
            oldValue?.removeFromSuperview()
            if let noticeField {
                noticeField.isHidden = review != nil
                addSubview(noticeField)
            }
            arrange()
        }
    }

    var notice: NSView? {
        didSet {
            if oldValue !== notice { noticeField = nil }
            oldValue?.removeFromSuperview()
            if let notice { addSubview(notice) }
            editor.isHidden = review != nil || notice != nil || table != nil
            arrange()
        }
    }
    /// Shown in the editor's place while it is set: the file as a table (CSV, TSV). The text is still the editor's.
    var table: NSView? {
        didSet {
            guard table !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let table { addSubview(table, positioned: .below, relativeTo: bar) }
            editor.isHidden = review != nil || notice != nil || table != nil
            arrange()
        }
    }
    /// The status bar along the bottom. Its room is kept from launch (`keepsStatusRoom`) while the bar itself is
    /// built after the first frame, with the toolbar: the text does not get shorter under the user's eyes.
    var status: StatusBar? {
        didSet {
            oldValue?.removeFromSuperview()
            if let status { addSubview(status); tint() }
            arrange()
        }
    }
    var keepsStatusRoom = false { didSet { arrange() } }
    override var isFlipped: Bool { true }

    /// Over the editor's top, under the window's toolbar: the text scrolling up behind it shows through,
    /// blurred, as a Finder window's does.
    private let bar = NSVisualEffectView()
    private let wash = NSView()  // the page's own colour over the blur, as Safari's bar is the colour of its page
    private let rule = NSBox()   // a hairline under the bar, so the bar and the text below it do not run together

    init(editor: EditorView) {
        self.editor = editor
        super.init(frame: .zero)
        autoresizesSubviews = false
        addSubview(editor)
        bar.material = .menu   // clearly see-through, and a shade off the editor's own background
        bar.blendingMode = .withinWindow
        // A window in the background has a plain bar, as Finder's does. (Debug captures are of background windows.)
        bar.state = ProcessInfo.processInfo.environment["MODEST_BAR_ACTIVE"] != nil ? .active : .followsWindowActiveState
        addSubview(bar)
        wash.wantsLayer = true
        bar.addSubview(wash)
        NotificationCenter.default.addObserver(self, selector: #selector(tint), name: Settings.changed, object: nil)
        rule.boxType = .custom
        rule.borderWidth = 0
        rule.fillColor = .separatorColor
        addSubview(rule)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        arrange()
        tint()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        tint()
    }

    /// Nearly opaque: the text scrolling up behind the bar is a faint shadow of itself, not a grey band.
    @objc private func tint() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let bg = Theme.named(Settings.themeFamily, dark: dark).background
        wash.layer?.backgroundColor = bg.withAlphaComponent(0.86).cgColor
        status?.layer?.backgroundColor = bg.cgColor
        review?.layer?.backgroundColor = bg.cgColor
    }

    required init?(coder: NSCoder) { fatalError() }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        arrange()
    }

    /// The find strip lays its controls out with constraints, and that makes AppKit lay this view out too:
    /// the frames set here are put back after it.
    override func layout() {
        super.layout()
        arrange()
    }

    func arrange() {
        guard bounds.width > 0 else { return }
        // AppKit may reset individual frames during layout. Only repair those that changed.
        func place(_ view: NSView?, _ frame: NSRect) {
            if let view, view.frame != frame { view.frame = frame }
        }
        // The content runs under the title bar and the toolbar (full-size content view): the editor fills it
        // all and is told how much of its top is covered; the bar that blurs that part lies over it.
        var top = topInset
        if let window, window.styleMask.contains(.fullSizeContentView), let content = window.contentView {
            top += content.frame.height - window.contentLayoutRect.maxY
        }
        if let strip {
            place(strip, NSRect(x: 0, y: top, width: bounds.width, height: FindToolbar.stripHeight))
            top += FindToolbar.stripHeight
        }
        if move != nil {
            moveLabel.isHidden = review != nil || notice != nil || table != nil
            if !moveLabel.isHidden {
                place(moveLabel, NSRect(x: 12, y: top + 5, width: max(0, bounds.width - 24), height: 17))
                top += 26
            }
        }
        if let field = noticeField, review == nil {
            let height = field.intrinsicContentSize.height
            place(field, NSRect(x: 12, y: top + 8, width: max(0, bounds.width - 24), height: height))
            top += height + 16
        }
        if let review {
            place(review, NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top)))
        }
        let bottom = status != nil || keepsStatusRoom ? StatusBar.height : 0
        place(editor, NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - bottom)))
        editor.topInset = top
        place(bar, NSRect(x: 0, y: 0, width: bounds.width, height: top))
        place(wash, bar.bounds)
        let hair = 1 / (window?.backingScaleFactor ?? 2)
        place(rule, NSRect(x: 0, y: top - hair, width: bounds.width, height: hair))
        place(table, NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top - bottom)))
        place(notice, NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top - bottom)))
        place(status, NSRect(x: 0, y: bounds.height - bottom, width: bounds.width, height: bottom))
    }
}
