import AppKit

/// What the popups over the editor have in common — Go to File and Find in Files, the list of places a name
/// leads to, the outline, the lines a change replaced. Each is the page's own colour and opaque, as IDEA's are:
/// no glass with the text showing through. The chosen row of a list is the same light, rounded bar in all.
@MainActor enum Popup {
    /// The corners of every popup.
    static let radius: CGFloat = 12

    static func isDark(_ view: NSView) -> Bool { view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

    /// The editor's ground in the theme chosen, for the appearance the view is in.
    static func page(for view: NSView) -> NSColor { NSColor(packed: Theme.named(Settings.themeFamily, dark: isDark(view)).bg) }

    static func drawNeutralSelection(in view: NSTableRowView) {
        NSColor.labelColor.withAlphaComponent(isDark(view) ? 0.14 : 0.095).setFill()
        NSBezierPath(roundedRect: view.bounds.insetBy(dx: 8, dy: 1), xRadius: 6, yRadius: 6).fill()
    }

    /// The chosen row as IDEA marks it: light blue, rounded, inset from the sides, the text on it as it was.
    final class Row: NSTableRowView {
        var neutral = false
        override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
        override func drawSelection(in dirtyRect: NSRect) {
            if neutral { Popup.drawNeutralSelection(in: self); return }
            (Popup.isDark(self) ? NSColor(srgbRed: 0.20, green: 0.27, blue: 0.42, alpha: 1) : NSColor(srgbRed: 0.84, green: 0.89, blue: 1, alpha: 1)).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 8, dy: 1), xRadius: 6, yRadius: 6).fill()
        }
    }

    /// The shadow of all of them, at one of two heights: a window that opens over the text (a search, a list of
    /// places) stands higher off it than a note that belongs to a line of it (the change peek). The same shadow,
    /// only longer — not, as it was, the system's for one and a layer's own for another.
    static func shade(_ view: NSView, raised: Bool) {
        view.shadow = NSShadow()   // without one AppKit clears what the layer is given below
        let layer = view.layer
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = raised ? 0.26 : 0.2
        layer?.shadowRadius = raised ? 16 : 3.5
        layer?.shadowOffset = CGSize(width: 0, height: raised ? -6 : -1)
    }

    /// The hairline round a popup.
    static func edge(for view: NSView) -> NSColor { isDark(view) ? NSColor(white: 1, alpha: 0.22) : NSColor(white: 0, alpha: 0.16) }

    /// The window every popup is: nothing of the system's — no frame, no shadow, clear — and in it a card of the
    /// page's colour with the popups' corners, hairline and shadow. It can take the keyboard, and floats over the
    /// editor's window as its child.
    final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
        /// Esc, or a press on the shadow round the card.
        var onCancel: (() -> Void)?
        override func cancelOperation(_ sender: Any?) { onCancel?() }

        private static let margin: CGFloat = 40   // room for the shadow
        private let root = Outside(), shadow = NSView(), card = NSView()

        init(size: NSSize) {
            let m = Panel.margin
            super.init(contentRect: NSRect(x: 0, y: 0, width: size.width + 2 * m, height: size.height + 2 * m), styleMask: [.borderless], backing: .buffered, defer: true)
            isOpaque = false
            backgroundColor = .clear
            hasShadow = false
            isMovable = false
            isReleasedWhenClosed = false
            hidesOnDeactivate = false   // (closed on losing the keyboard instead, which deactivating does too)
            animationBehavior = .utilityWindow
            root.frame = NSRect(x: 0, y: 0, width: size.width + 2 * m, height: size.height + 2 * m)
            root.onPress = { [weak self] in self?.onCancel?() }
            root.wantsLayer = true   // or the shadow is cut at its view's edge
            for v in [shadow, card] {
                v.frame = root.bounds.insetBy(dx: m, dy: m)
                v.autoresizingMask = [.width, .height]
                v.wantsLayer = true
                v.layer?.cornerRadius = Popup.radius
                root.addSubview(v)
            }
            Popup.shade(shadow, raised: true)
            card.clipsToBounds = true
            card.layer?.masksToBounds = true
            card.layer?.borderWidth = 0.5
            contentView = root
        }

        /// What the popup shows, filling the card.
        var content: NSView? {
            didSet {
                oldValue?.removeFromSuperview()
                guard let content else { return }
                content.frame = card.bounds
                content.autoresizingMask = [.width, .height]
                card.addSubview(content)
            }
        }

        /// The page's colour, and the hairline that goes with it.
        func tint(like view: NSView) {
            let page = Popup.page(for: view).cgColor
            card.layer?.backgroundColor = page
            shadow.layer?.backgroundColor = page
            card.layer?.borderColor = Popup.edge(for: view).cgColor
        }

        /// Puts the card at `frame`, in screen coordinates.
        func place(_ frame: NSRect) { setFrame(frame.insetBy(dx: -Panel.margin, dy: -Panel.margin), display: true) }

        /// The window extends past the card to draw its shadow. Resize at the visible edge.
        func enableResizing(minimum: NSSize, onResize: @escaping (NSSize) -> Void) {
            let border = ResizeBorder(frame: root.bounds)
            border.autoresizingMask = [.width, .height]
            border.minimum = minimum
            border.onResize = onResize
            root.addSubview(border)
        }

        private final class ResizeBorder: NSView {
            typealias Position = NSCursor.FrameResizePosition
            var minimum = NSSize.zero
            var onResize: ((NSSize) -> Void)?
            private var drag: (edge: Position, start: NSPoint, frame: NSRect, screen: NSRect)?
            private var card: NSRect { bounds.insetBy(dx: Panel.margin, dy: Panel.margin) }

            private var handles: [(Position, NSRect)] {
                let r = card.insetBy(dx: -6, dy: -6)
                let edge: CGFloat = 9, corner: CGFloat = 16
                let x = r.maxX - corner, y = r.maxY - corner
                return [
                    (.bottomLeft, NSRect(x: r.minX, y: r.minY, width: corner, height: corner)),
                    (.bottomRight, NSRect(x: x, y: r.minY, width: corner, height: corner)),
                    (.topLeft, NSRect(x: r.minX, y: y, width: corner, height: corner)),
                    (.topRight, NSRect(x: x, y: y, width: corner, height: corner)),
                    (.left, NSRect(x: r.minX, y: r.minY + corner, width: edge, height: r.height - 2 * corner)),
                    (.right, NSRect(x: r.maxX - edge, y: r.minY + corner, width: edge, height: r.height - 2 * corner)),
                    (.bottom, NSRect(x: r.minX + corner, y: r.minY, width: r.width - 2 * corner, height: edge)),
                    (.top, NSRect(x: r.minX + corner, y: r.maxY - edge, width: r.width - 2 * corner, height: edge))
                ]
            }

            override func resetCursorRects() {
                for (edge, rect) in handles { addCursorRect(rect, cursor: .frameResize(position: edge, directions: .all)) }
            }

            override func hitTest(_ point: NSPoint) -> NSView? {
                let local = convert(point, from: superview)
                return handles.contains { $0.1.contains(local) } ? self : nil
            }

            override func mouseDown(with event: NSEvent) {
                guard let window, let screen = window.screen?.visibleFrame else { return }
                let local = convert(event.locationInWindow, from: nil)
                guard let edge = handles.first(where: { $0.1.contains(local) })?.0 else { return }
                drag = (edge, window.convertPoint(toScreen: event.locationInWindow), window.convertToScreen(convert(card, to: nil)), screen)
            }

            override func mouseDragged(with event: NSEvent) {
                guard let drag, let panel = window as? Panel else { return }
                let point = panel.convertPoint(toScreen: event.locationInWindow)
                let dx = (point.x - drag.start.x).rounded(), dy = (point.y - drag.start.y).rounded()
                let frame = drag.frame, screen = drag.screen
                var left = frame.minX, right = frame.maxX, bottom = frame.minY, top = frame.maxY
                if [.left, .topLeft, .bottomLeft].contains(drag.edge) { left = max(screen.minX, min(left + dx, right - minimum.width)) }
                if [.right, .topRight, .bottomRight].contains(drag.edge) { right = min(screen.maxX, max(right + dx, left + minimum.width)) }
                if [.bottom, .bottomLeft, .bottomRight].contains(drag.edge) { bottom = max(screen.minY, min(bottom + dy, top - minimum.height)) }
                if [.top, .topLeft, .topRight].contains(drag.edge) { top = min(screen.maxY, max(top + dy, bottom + minimum.height)) }
                panel.place(NSRect(x: left, y: bottom, width: right - left, height: top - bottom))
            }

            override func mouseUp(with event: NSEvent) {
                if let drag, card.size != drag.frame.size { onResize?(card.size) }
                drag = nil
            }
        }
    }

    /// The clear ground round the card: a press on it is a press outside the popup.
    private final class Outside: NSView {
        var onPress: (() -> Void)?
        override func mouseDown(with event: NSEvent) { onPress?() }
    }

    /// Selectable, scrollable metadata in a Drop.
    class Info: NSViewController {
        private let padding: CGFloat
        private(set) var text: NSAttributedString
        var textView: NSTextView? { (view as? NSScrollView)?.documentView as? NSTextView }

        init(text: NSAttributedString, width: CGFloat, padding: CGFloat) {
            self.text = text
            self.padding = padding
            super.init(nibName: nil, bundle: nil)
            sizeToFit(width: width)
        }
        required init?(coder: NSCoder) { fatalError() }

        private func sizeToFit(width: CGFloat) {
            let room = NSSize(width: width - 2 * padding, height: 520)
            let tall = text.boundingRect(with: room, options: [.usesLineFragmentOrigin, .usesFontLeading]).height.rounded(.up)
            preferredContentSize = NSSize(width: width, height: min(520, tall + 2 * padding))
        }

        func update(_ text: NSAttributedString) {
            self.text = text
            sizeToFit(width: preferredContentSize.width)
            textView?.textStorage?.setAttributedString(text)
        }

        override func loadView() {
            let scroll = NSTextView.scrollableTextView()
            scroll.frame = NSRect(origin: .zero, size: preferredContentSize)
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.scrollerStyle = .overlay
            if let textView = scroll.documentView as? NSTextView {
                textView.isEditable = false
                textView.isSelectable = true
                textView.drawsBackground = false
                textView.textContainerInset = NSSize(width: padding - 5, height: padding)
                textView.textStorage?.setAttributedString(text)
            }
            view = scroll
        }
    }

    /// A list that drops from a place in the window — the places a name leads to, the outline — in a `Panel`, not in
    /// the system's popover: that one is glass. Gone on Esc, on a click elsewhere, on anything that takes the keyboard.
    @MainActor final class Drop: NSObject, NSWindowDelegate {
        private let content: NSViewController
        private lazy var panel: Panel = {
            let p = Panel(size: content.preferredContentSize)
            p.content = content.view
            p.delegate = self
            p.onCancel = { [weak self] in self?.close() }
            return p
        }()

        init(content: NSViewController, animated: Bool = true) {
            self.content = content
            super.init()
            if !animated { panel.animationBehavior = .none }
        }

        var isShown: Bool { panel.isVisible }
        /// A question that waits for its answer stays when the keyboard goes elsewhere (another app comes forward).
        var stays = false
        var onClose: (() -> Void)?
        /// Until it is closed, nothing else in the app takes a click or a key: as an alert's sheet would hold them.
        func focus(_ view: NSView) { panel.makeFirstResponder(view) }
        func waitUntilClosed() { if panel.isVisible { NSApp.runModal(for: panel) } }

        /// Under `rect` of `view`, its left edge a little to the left of the rect's; `trailing`: its right edge under the rect's;
        /// `centered`: its middle under the rect's. `above`: over the rect, when what is under it is not the place.
        func show(under rect: NSRect, of view: NSView, trailing: Bool = false, centered: Bool = false, above: Bool = false) {
            guard let window = view.window else { return }
            let size = content.preferredContentSize, by = window.convertToScreen(view.convert(rect, to: nil))
            var x = centered ? by.midX - size.width / 2 : trailing ? by.maxX - size.width : by.minX - 22
            let room = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
            if centered, window.frame.width >= size.width + 16 {   // a question stays over its own window
                x = max(window.frame.minX + 8, min(x, window.frame.maxX - size.width - 8))
            }
            x = max(room.minX + 8, min(x, room.maxX - size.width - 8))
            let below = by.minY - 6 - size.height, over = by.maxY + 6
            let top = room.maxY - size.height - 8
            let y = below < room.minY + 8 || (above && over <= top) ? min(over, top) : below
            panel.tint(like: view)
            panel.place(NSRect(x: x, y: y, width: size.width, height: size.height))
            if panel.parent == nil { window.addChildWindow(panel, ordered: .above) }
            panel.makeKeyAndOrderFront(nil)
        }

        func close() {
            guard panel.isVisible else { return }
            let parent = panel.parent
            parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            if NSApp.keyWindow == nil || NSApp.keyWindow === panel { parent?.makeKey() }
            onClose?()
        }

        func windowDidResignKey(_ notification: Notification) { if !stays { close() } }
    }

    /// A question asked where its subject is — "Delete 3 rows?" by the rows — in a `Panel` like every popup, not in
    /// the system's alert: that one is a sheet of glass over the whole window. Return says the first answer; Esc
    /// says no by closing it.
    ///
    /// Asked two ways. `ask` goes on at once and calls back on yes; a click elsewhere closes it, which is a no.
    /// `choose` and `prompt` wait for the answer as an alert does — nothing else takes a click meanwhile — for the
    /// questions the caller cannot go on without: unsaved changes on quitting, a file changed under a Save.
    @MainActor final class Question: NSViewController {
        struct Answer {
            var title: String, destructive = false
            init(_ title: String, destructive: Bool = false) { self.title = title; self.destructive = destructive }
        }

        private static var shown: Question?   // (kept while it is asked: nothing else holds it)
        private let text: String, detail: String?, answers: [Answer], cancel: String?, value: String?
        private var then: ((Int) -> Void)?
        private var chosen: Int?
        private var field: NSTextField?
        private lazy var drop = Drop(content: self)

        /// Under the middle of `rect` — what the question is about — or over it when there is no room under it in the view.
        static func ask(_ text: String, confirm: String, destructive: Bool = false, under rect: NSRect, of view: NSView, then answer: @escaping () -> Void) {
            ask(text, answers: [Answer(confirm, destructive: destructive)], under: rect, of: view) { _ in answer() }
        }

        /// As above, with a line of explanation and a name for the answer that is "no" (nil: Cancel).
        static func ask(_ text: String, detail: String? = nil, answers: [Answer], cancel: String? = nil, under rect: NSRect, of view: NSView, then answer: @escaping (Int) -> Void) {
            if let scripted = script(text, answers) { if let scripted { answer(scripted) }; return }
            let q = Question(text: text, detail: detail, answers: answers, cancel: cancel ?? String(localized: .actionCancel), value: nil)
            q.then = answer
            q.show(under: rect, of: view)
        }

        /// Waits for the answer: which of `answers`, or nil — Cancel, Esc. `cancel: nil` leaves only the answers (a notice with its OK).
        static func choose(_ text: String, detail: String? = nil, answers: [Answer], cancel: String? = String(localized: .actionCancel), under rect: NSRect, of view: NSView) -> Int? {
            if let scripted = script(text, answers) { return scripted }
            guard view.window != nil else { return nil }
            let q = Question(text: text, detail: detail, answers: answers, cancel: cancel, value: nil)
            q.wait(under: rect, of: view)
            return q.chosen
        }

        /// A question answered by typing: the text of the field, or nil.
        static func prompt(_ text: String, value: String, confirm: String, under rect: NSRect, of view: NSView) -> String? {
            if let scripted = script(text, [Answer(confirm)]) { return scripted == nil ? nil : scriptedText ?? value }
            guard view.window != nil else { return nil }
            let q = Question(text: text, detail: nil, answers: [Answer(confirm)], cancel: String(localized: .actionCancel), value: value)
            q.wait(under: rect, of: view)
            return q.chosen == nil ? nil : q.field?.stringValue
        }

        // MARK: A test's answers

        /// What was asked in this run, and what it was told: "Reload “a.txt”? [Reload] -> Reload".
        private(set) static var asked = [String]()
        private static var scriptedText: String?
        private static var replies: [String] = (ProcessInfo.processInfo.environment["MODEST_ANSWER"] ?? "").split(separator: "|").map(String.init)

        /// A run with a dump shows no question — there is nobody to answer it, and it would stand on the user's screen:
        /// each takes the next of `MODEST_ANSWER="Reload|Cancel|=12:3"` (an answer's title; "=…" is typed into a field),
        /// and with none left it is a no. nil: not such a run. `.some(nil)`: answered no.
        private static func script(_ text: String, _ answers: [Answer]) -> Int??  {
            let env = ProcessInfo.processInfo.environment
            guard env["MODEST_DUMP"] != nil, env["MODEST_ANSWER"] != "show" else { return nil }   // ("show": the real popup, for a picture of it)
            var reply = replies.isEmpty ? nil : replies.removeFirst()
            scriptedText = nil
            if let typed = reply, typed.hasPrefix("=") { scriptedText = String(typed.dropFirst()); reply = answers.first?.title }
            let index = reply.flatMap { r in answers.firstIndex { $0.title == r } }
            asked.append("\(text) [\(answers.map(\.title).joined(separator: " | "))] -> \(index.map { answers[$0].title } ?? "no")\(scriptedText.map { " " + $0 } ?? "")")
            return .some(index)
        }

        // MARK: The popup

        private func show(under rect: NSRect, of view: NSView) {
            Question.shown?.drop.close()
            Question.shown = self
            loadViewIfNeeded()   // (its size is what the panel is made to)
            let height = preferredContentSize.height + 12, bounds = view.bounds
            // (a flipped view's "under" is its larger y)
            let below = view.isFlipped ? rect.maxY + height <= bounds.maxY : rect.minY - height >= bounds.minY
            let over = view.isFlipped ? rect.minY - height >= bounds.minY : rect.maxY + height <= bounds.maxY
            var by = rect
            if !below && !over {   // it fills the view: inside it then, at its foot
                by = NSRect(x: rect.minX, y: view.isFlipped ? bounds.maxY - height - 12 : bounds.minY + height + 12, width: rect.width, height: 0)
            }
            drop.onClose = { [weak self] in
                guard let self else { return }
                if Question.shown === self { Question.shown = nil }
                if self.drop.stays { NSApp.stopModal() }
                if let chosen = self.chosen { self.then?(chosen) }
                self.then = nil
            }
            drop.show(under: by, of: view, centered: true, above: !below && over)
            if let field { drop.focus(field) }
        }

        private func wait(under rect: NSRect, of view: NSView) {
            drop.stays = true
            show(under: rect, of: view)
            drop.waitUntilClosed()
        }

        private init(text: String, detail: String?, answers: [Answer], cancel: String?, value: String?) {
            self.text = text; self.detail = detail; self.answers = answers; self.cancel = cancel; self.value = value
            super.init(nibName: nil, bundle: nil)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func loadView() {
            let label = NSTextField(labelWithString: text)
            label.font = .systemFont(ofSize: 13, weight: .medium)
            var buttons = [NSButton]()
            if let cancel { buttons.append(NSButton(title: cancel, target: self, action: #selector(decline))) }
            // The first answer is the one Return gives, and stands last, where the hand expects it.
            for (i, answer) in answers.enumerated().reversed() {
                let button = NSButton(title: answer.title, target: self, action: #selector(agree(_:)))
                button.tag = i
                button.hasDestructiveAction = answer.destructive
                if i == 0 { button.keyEquivalent = "\r" }
                buttons.append(button)
            }
            // One answer and nothing to explain: the question and its buttons in a line, by what it is about.
            if detail == nil, value == nil, answers.count == 1 {
                let row = NSStackView(views: [label] + buttons)
                row.spacing = 8
                row.setCustomSpacing(18, after: label)
                row.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 12)
                view = row
                preferredContentSize = row.fittingSize
                return
            }
            let width: CGFloat = 340
            label.lineBreakMode = .byWordWrapping
            label.maximumNumberOfLines = 0
            label.preferredMaxLayoutWidth = width
            var rows: [NSView] = [label]
            if let detail, !detail.isEmpty {
                let note = NSTextField(wrappingLabelWithString: detail)
                note.font = .systemFont(ofSize: 12)
                note.textColor = .secondaryLabelColor
                note.preferredMaxLayoutWidth = width
                rows.append(note)
            }
            if let value {
                let field = NSTextField(string: value)
                field.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
                field.widthAnchor.constraint(equalToConstant: width).isActive = true
                rows.append(field)
                self.field = field
            }
            let row = NSStackView(views: buttons)
            row.spacing = 8
            let column = NSStackView(views: rows + [row])
            column.orientation = .vertical
            column.alignment = .leading
            column.spacing = 8
            column.setCustomSpacing(14, after: rows.last!)
            column.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 12, right: 16)
            // The buttons stand at the right, as an alert's do.
            let space = NSView()
            space.setContentHuggingPriority(.init(1), for: .horizontal)
            row.insertArrangedSubview(space, at: 0)
            row.widthAnchor.constraint(equalToConstant: width).isActive = true
            column.widthAnchor.constraint(equalToConstant: width + 32).isActive = true
            view = column
            preferredContentSize = column.fittingSize
        }

        @objc private func decline() { drop.close() }
        @objc private func agree(_ sender: NSButton) {
            chosen = sender.tag
            drop.close()
        }
    }
}
