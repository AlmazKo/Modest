import AppKit

/// The open files, in the toolbar where the window's title was: names only, the selected one marked, a dot on
/// those with unsaved changes. They keep their width and scroll sideways when there are too many. At the
/// right end, once for the window: the git branch and what the editor has to say (loading, syntax errors).
final class TabStrip: NSView, NSViewToolTipOwner, NSTextFieldDelegate {
    struct Tab: Equatable {
        var title: String
        var detail: String?    // the folder, when two tabs have the same name
        var path: String?
        var dirty = false, preview = false
        var outside = false    // a file from outside the open folder: a small ↗ where the close mark goes
        var revision: String?   // historical path, with no rename or reveal actions
    }

    var tabs = [Tab]() { didSet { measure() } }
    var selected = 0 { didSet { reveal(selected); canvas.needsDisplay = true } }
    var status: NSAttributedString? { didSet { measure() } }
    var onSelect: ((Int) -> Void)?
    var onClose: ((Int) -> Void)?
    var onCloseMany: (([Int]) -> Void)?
    var onPin: ((Int) -> Void)?
    var onRename: ((Int, String) -> Void)?   // the tab's file is to be called this

    private var widths = [CGFloat]()
    private var offset: CGFloat = 0 { didSet { placeTips() } }   // (every change of widths or room comes through clampOffset, which sets it)
    private var hover: Int?
    private var pointer = NSPoint(x: -1, y: -1)
    private let gap: CGFloat = 0, pad: CGFloat = 12, closeW: CGFloat = 16, dotW: CGFloat = 11, iconW: CGFloat = 19
    private var showIcons = Settings.tabIcons, showExtensions = Settings.tabExtensions

    private var rightClicks: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: Settings.changed, object: nil)
        if window != nil { NotificationCenter.default.addObserver(self, selector: #selector(restyle), name: Settings.changed, object: nil) }
        // The toolbar keeps right clicks to itself: they never reach a view inside one of its items, so the
        // tab's menu is opened from here, where every event of the application passes.
        if let rightClicks { NSEvent.removeMonitor(rightClicks) }
        rightClicks = window == nil ? nil : NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { [weak self] event in
            guard let self, event.window === self.window, self.index(at: self.point(event)) != nil, let menu = self.menu(for: event) else { return event }
            if TabStrip.debugging {
                FileHandle.standardError.write("tab menu opens: \(menu.items.map { $0.isSeparatorItem ? "—" : $0.title }.joined(separator: " | "))\n".data(using: .utf8)!)
            } else {
                NSMenu.popUpContextMenu(menu, with: event, for: self)
            }
            return nil
        }
    }
    private static let debugging = ProcessInfo.processInfo.environment["MODEST_DUMP"] != nil

    /// An arrow over the tabs: the editor lies under the whole bar, and its text cursor would show through.
    override func resetCursorRects() { addCursorRect(bounds.insetBy(dx: 0, dy: -(tall - bounds.height) / 2), cursor: .arrow) }

    /// Debug: a right click on a tab, sent the way the mouse sends it.
    func debugRightClick(_ index: Int) {
        guard tabs.indices.contains(index), let window, let event = NSEvent.mouseEvent(with: .rightMouseDown, location: canvas.convert(NSPoint(x: frame(of: index).midX, y: tall / 2), to: nil),
              modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
        NSApp.postEvent(event, atStart: false)
    }

    @objc private func restyle() {
        guard showIcons != Settings.tabIcons || showExtensions != Settings.tabExtensions else { return }
        showIcons = Settings.tabIcons
        showExtensions = Settings.tabExtensions
        measure()
    }

    /// The name as the tab shows it: without its extension when those are switched off (".gitignore" keeps its own).
    private func name(_ tab: Tab) -> String {
        guard !showExtensions, tab.path != nil else { return tab.title }
        let stem = (tab.title as NSString).deletingPathExtension
        return stem.isEmpty ? tab.title : stem
    }

    /// The file's icon in its colour — the tree's own — or a plain document for a kind without one.
    private func icon(_ tab: Tab) -> NSImage {
        let look = tab.path.flatMap { FileIcon.look(for: URL(fileURLWithPath: $0)) }
        let image = look?.image ?? FileIcon.document, tint = look?.tint ?? NSColor.secondaryLabelColor
        guard image.isTemplate else { return image }   // a logo in colours of its own
        return NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            tint.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 24) }

    /// The compact toolbar gives its items 24 points of height and no more. The tabs are drawn taller than
    /// that, in a view of their own that reaches past this one above and below; the clicks stay with this one.
    private final class Canvas: NSView {
        var paint: (() -> Void)?
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) { paint?() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    private let canvas = Canvas()
    private let tall: CGFloat = 30

    override init(frame: NSRect) {
        super.init(frame: frame)
        canvas.paint = { [weak self] in self?.paint() }
        addSubview(canvas)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        canvas.frame = NSRect(x: 0, y: (bounds.height - tall) / 2, width: bounds.width, height: tall)
    }
    private func point(_ event: NSEvent) -> NSPoint { canvas.convert(event.locationInWindow, from: nil) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        canvas.frame = NSRect(x: 0, y: (newSize.height - tall) / 2, width: newSize.width, height: tall)
        reveal(selected)
    }

    private func font(_ tab: Tab, selected: Bool) -> NSFont {
        let base = NSFont.systemFont(ofSize: 13)   // the chosen tab is told by its fill and its colour, not by weight
        return tab.preview ? NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask) : base
    }

    private func text(_ index: Int) -> NSAttributedString {
        let tab = tabs[index], on = index == selected
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        let s = NSMutableAttributedString(string: name(tab), attributes: [.font: font(tab, selected: on), .foregroundColor: on ? NSColor.labelColor : NSColor.secondaryLabelColor, .paragraphStyle: style])
        if let detail = tab.detail {
            s.append(NSAttributedString(string: " — " + detail, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.tertiaryLabelColor, .paragraphStyle: style]))
        }
        return s
    }

    private func measure() {
        widths = tabs.indices.map { i in
            // Measured as selected (the wider face), so choosing a tab does not shift the others.
            let tab = tabs[i]
            var w = NSAttributedString(string: name(tab), attributes: [.font: font(tab, selected: true)]).size().width
            if let detail = tab.detail { w += NSAttributedString(string: " — " + detail, attributes: [.font: NSFont.systemFont(ofSize: 12)]).size().width }
            let width = min(240, max(64, ceil(w) + pad * 2 + closeW + (tab.dirty ? dotW : 0) + (showIcons ? iconW : 0)))
            // A tab being renamed widens to hold its whole name with room to type: the field stays inside its pill.
            guard renaming?.index == i else { return width }
            let whole = NSAttributedString(string: tab.title, attributes: [.font: font(tab, selected: true)]).size().width
            return max(width, min(400, max(220, ceil(whole) + 80 + (showIcons ? iconW : 0))))
        }
        if selected >= tabs.count { selected = max(0, tabs.count - 1) }
        reveal(selected)
        canvas.needsDisplay = true
    }

    /// The room for tabs: what the status at the right end leaves.
    private var room: CGFloat { max(0, bounds.width - (status.map { ceil($0.size().width) + 16 } ?? 0)) }
    private var total: CGFloat { widths.reduce(0, +) + gap * CGFloat(max(0, widths.count - 1)) }

    /// Where a question about that tab's file hangs from; nil — the tab is not there, or is scrolled out of sight.
    func place(of index: Int) -> NSRect? {
        guard widths.indices.contains(index), window != nil else { return nil }
        let r = frame(of: index).intersection(NSRect(x: 0, y: 0, width: room, height: tall))
        return r.width > 8 ? r : nil
    }

    private func frame(of index: Int) -> NSRect {
        let x = widths[..<index].reduce(0, +) + gap * CGFloat(index) - offset
        return NSRect(x: x, y: 0, width: widths[index], height: tall)
    }

    private func clampOffset() { offset = max(0, min(offset, total - room)) }

    /// A tooltip area per tab, saying its file's path — and so its whole name, which a long one does not get in the tab.
    /// One toolTip for the whole strip would be shown once and keep the first tab's text as the pointer moved on.
    private func placeTips() {
        removeAllToolTips()
        let visible = NSRect(x: 0, y: 0, width: room, height: bounds.height)
        for i in tabs.indices {
            let f = convert(frame(of: i), from: canvas).intersection(visible)
            if !f.isEmpty { addToolTip(f, owner: self, userData: nil) }
        }
    }

    /// Scrolls just enough for the tab to be whole.
    private func reveal(_ index: Int) {
        guard widths.indices.contains(index) else { clampOffset(); return }
        let f = frame(of: index)
        if f.minX < 0 { offset += f.minX } else if f.maxX > room { offset += f.maxX - room }
        clampOffset()
    }

    private func index(at point: NSPoint) -> Int? {
        guard point.x < room else { return nil }
        return widths.indices.first { frame(of: $0).contains(point) }
    }

    private func closeRect(_ index: Int) -> NSRect {
        let f = frame(of: index)
        return NSRect(x: f.maxX - closeW - 8, y: (f.height - closeW) / 2, width: closeW, height: closeW)
    }

    /// The fill of the tab that is chosen: white on the grey of the strip, a lighter grey in the dark.
    private static let chosen = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.17) : .white }

    private func paint() {
        if let status {
            let size = status.size()
            status.draw(at: NSPoint(x: bounds.width - ceil(size.width) - 4, y: (tall - size.height) / 2))
        }
        // A partially visible tab and its hover fill must stay inside the rounded strip.
        let h = tall, from = max(0, -offset), to = min(room, total - offset)
        guard to > from else { return }
        let strip = NSBezierPath(roundedRect: NSRect(x: from, y: 0, width: to - from, height: h), xRadius: h / 2, yRadius: h / 2)
        NSGraphicsContext.saveGraphicsState()
        NSColor.labelColor.withAlphaComponent(0.07).setFill()
        strip.fill()
        strip.addClip()
        for i in tabs.indices {
            let f = frame(of: i)
            guard f.maxX > 0, f.minX < room else { continue }
            let tab = tabs[i], on = i == selected
            let pill = NSBezierPath(roundedRect: f.insetBy(dx: 2, dy: 2), xRadius: (h - 4) / 2, yRadius: (h - 4) / 2)
            if on {
                NSGraphicsContext.saveGraphicsState()
                let shadow = NSShadow()
                shadow.shadowColor = NSColor.black.withAlphaComponent(0.16)
                shadow.shadowBlurRadius = 2.5
                shadow.shadowOffset = NSSize(width: 0, height: -0.5)
                shadow.set()
                TabStrip.chosen.setFill()
                pill.fill()
                NSGraphicsContext.restoreGraphicsState()
            } else if i == hover {
                NSColor.labelColor.withAlphaComponent(0.06).setFill()
                pill.fill()
            }
            // A hairline between two tabs neither of which is lit.
            if i + 1 < tabs.count, !on, i != hover, i + 1 != selected, i + 1 != hover {
                NSColor.labelColor.withAlphaComponent(0.13).setFill()
                NSRect(x: f.maxX - 0.5, y: 8, width: 1, height: h - 16).fill()
            }
            var x = f.minX + pad
            if tab.dirty {
                NSColor.systemOrange.setFill()
                NSBezierPath(ovalIn: NSRect(x: x, y: f.midY - 3, width: 6, height: 6)).fill()
                x += dotW
            }
            // The close mark, right of the name. A file from outside the folder has a ↗ in its place, until the pointer comes.
            let closing = i == hover || (on && !tab.outside), away = tab.outside && !closing
            if showIcons {
                icon(tab).draw(in: NSRect(x: x, y: f.midY - 8, width: 16, height: 16), from: .zero, operation: .sourceOver,
                               fraction: on ? 1 : 0.75, respectFlipped: true, hints: nil)
                x += iconW
            }
            let label = text(i), th = label.size().height
            label.draw(with: NSRect(x: x, y: (f.height - th) / 2, width: f.maxX - x - (closing || away ? closeW + 10 : pad), height: th), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            // The ↗ takes the close mark's place and size — measured on screen, ink to ink — so nothing moves or
            // changes size when the pointer comes and goes. Both come out 7 points square, the ↗ needing 8.1 of its 8 points and a quarter point's shift for that.
            if away, let mark = NSImage(systemSymbolName: "arrow.up.right", accessibilityDescription: String(localized: .tabOutsideTheFolder))?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold)) {
                let r = closeRect(i), tint = NSColor.tertiaryLabelColor
                let image = NSImage(size: mark.size, flipped: false) { rect in
                    mark.draw(in: rect)
                    tint.set()
                    rect.fill(using: .sourceIn)   // the tint's own lightness, not a darkening of the black symbol
                    return true
                }
                let w = mark.size.width * 8.1 / 8, h = mark.size.height * 8.1 / 8
                image.draw(in: NSRect(x: r.midX + 0.25 - w / 2, y: r.midY - 0.25 - h / 2, width: w, height: h))
            }
            if closing, let mark = NSImage(systemSymbolName: "xmark", accessibilityDescription: String(localized: .actionClose))?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)) {
                let r = closeRect(i), tint = NSColor.secondaryLabelColor
                if r.contains(pointer) {   // under the pointer the mark gets a disc, to say it is a button
                    NSColor.labelColor.withAlphaComponent(0.1).setFill()
                    NSBezierPath(ovalIn: r.insetBy(dx: -2, dy: -2)).fill()
                }
                let image = NSImage(size: mark.size, flipped: false) { rect in
                    mark.draw(in: rect)
                    tint.set()
                    rect.fill(using: .sourceAtop)
                    return true
                }
                image.draw(in: NSRect(x: r.midX - mark.size.width / 2, y: r.midY - mark.size.height / 2, width: mark.size.width, height: mark.size.height))
            }
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        guard let i = index(at: canvas.convert(point, from: self)) else { return "" }
        let path = tabs[i].path.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? tabs[i].title
        return tabs[i].revision.map { path + "\n" + $0 } ?? path
    }

    // MARK: Mouse

    override func mouseMoved(with event: NSEvent) {
        pointer = point(event)
        let now = index(at: pointer)
        guard now != hover else { if now != nil { canvas.needsDisplay = true }; return }
        hover = now
        canvas.needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        pointer = NSPoint(x: -1, y: -1)
        if hover != nil { hover = nil; canvas.needsDisplay = true }
    }

    override func mouseDown(with event: NSEvent) {
        let point = point(event)
        guard let i = index(at: point) else {
            // Beside the tabs this is the window's title bar: it drags the window, and a double click zooms it.
            if event.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: event) }
            return
        }
        if closeRect(i).contains(point) { onClose?(i) }
        else if event.clickCount == 2 { onPin?(i) }
        else { onSelect?(i) }
    }

    override func otherMouseDown(with event: NSEvent) {
        if let i = index(at: point(event)) { onClose?(i) }
    }

    override func scrollWheel(with event: NSEvent) {
        let k: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
        let d = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        offset -= d * k
        clampOffset()
        canvas.needsDisplay = true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let i = index(at: point(event)) else { return nil }
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.tag = i
        }
        // IDEA's own, under its names.
        add(String(localized: .actionClose), #selector(menuClose(_:)))
        if tabs.count > 1 { add(String(localized: .tabCloseOtherTabs), #selector(menuCloseOthers(_:))) }
        add(String(localized: .tabCloseAllTabs), #selector(menuCloseAll(_:)))
        if i > 0 || i + 1 < tabs.count { menu.addItem(.separator()) }
        if i > 0 { add(String(localized: .tabCloseTabsToTheLeft), #selector(menuCloseLeft(_:))) }
        if i + 1 < tabs.count { add(String(localized: .tabCloseTabsToTheRight), #selector(menuCloseRight(_:))) }
        if tabs[i].path != nil, tabs[i].revision == nil {
            menu.addItem(.separator())
            add(String(localized: .tabRename), #selector(menuRename(_:)))
            add(String(localized: .treeCopyPath), #selector(menuCopyPath(_:)))
            add(String(localized: .commandRevealInFinder), #selector(menuReveal(_:)))
        }
        return menu
    }

    @objc private func menuClose(_ sender: NSMenuItem) { onClose?(sender.tag) }
    @objc private func menuCloseOthers(_ sender: NSMenuItem) { onCloseMany?(tabs.indices.filter { $0 != sender.tag }) }
    @objc private func menuCloseAll(_ sender: NSMenuItem) { onCloseMany?(Array(tabs.indices)) }
    @objc private func menuCloseLeft(_ sender: NSMenuItem) { onCloseMany?(Array(0..<sender.tag)) }
    @objc private func menuCloseRight(_ sender: NSMenuItem) { onCloseMany?(Array((sender.tag + 1)..<tabs.count)) }

    /// Debug: what the menu on a tab offers, and one of its items chosen by title.
    func debugMenu(_ index: Int, choose title: String? = nil) -> String {
        guard tabs.indices.contains(index), let event = NSEvent.mouseEvent(with: .rightMouseDown, location: canvas.convert(NSPoint(x: frame(of: index).midX, y: tall / 2), to: nil),
              modifierFlags: [], timestamp: 0, windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1), let menu = menu(for: event) else { return "" }
        if let title, let item = menu.items.first(where: { $0.title == title }), let action = item.action { _ = item.target?.perform(action, with: item) }
        return menu.items.map { $0.isSeparatorItem ? "—" : $0.title }.joined(separator: " | ")
    }
    // MARK: Rename

    /// The tab's name made a field, as the tree's row is for its Rename: the name without its extension chosen,
    /// Return renames, Esc or leaving it empty keeps the old name.
    private var renaming: (index: Int, field: NSTextField)?

    @objc private func menuRename(_ sender: NSMenuItem) { beginRename(sender.tag) }

    func beginRename(_ i: Int) {
        guard tabs.indices.contains(i), tabs[i].path != nil, tabs[i].revision == nil, renaming == nil else { return }
        let tab = tabs[i]
        let field = NSTextField(string: tab.title)
        renaming = (i, field)
        measure()   // the tab widens for it, and is scrolled into view
        let f = frame(of: i)
        let x = f.minX + pad + (tab.dirty ? dotW : 0) + (showIcons ? iconW : 0) - 4
        field.font = font(tab, selected: true)
        field.isBordered = false
        field.drawsBackground = true
        field.backgroundColor = .textBackgroundColor
        field.focusRingType = .none   // a square ring around a round tab: the field's own fill says it is being typed in
        field.wantsLayer = true
        field.layer?.cornerRadius = 5
        field.layer?.masksToBounds = true
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.formatter = FileNameFormatter()
        field.delegate = self
        let h = ceil(field.cell?.cellSize.height ?? 18) + 2
        field.frame = convert(NSRect(x: x, y: (tall - h) / 2, width: f.maxX - x - 8, height: h), from: canvas)
        addSubview(field)
        window?.makeFirstResponder(field)
        let stem = (tab.title as NSString).deletingPathExtension
        field.currentEditor()?.selectedRange = NSRange(location: 0, length: (stem.isEmpty ? tab.title : stem).utf16.count)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let (i, field) = renaming, notification.object as? NSTextField === field else { return }
        endRename()
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        if tabs.indices.contains(i), !name.isEmpty, name != tabs[i].title { onRename?(i, name) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)), renaming?.field === control else { return false }
        control.abortEditing()
        endRename()
        return true
    }

    private func endRename() {
        guard let (_, field) = renaming else { return }
        renaming = nil
        field.delegate = nil
        field.removeFromSuperview()
        measure()   // back to its own width
    }

    /// Debug: the field opened on a tab, `name` typed into it and the field left (as a click elsewhere leaves it);
    /// nil: Esc pressed in it instead.
    func debugRename(_ i: Int, to name: String?) {
        beginRename(i)
        guard let field = renaming?.field else { return }
        if let name {
            field.stringValue = name
            window?.makeFirstResponder(nil)
        } else {
            field.currentEditor()?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        }
    }

    /// Debug: the field opened on a tab and `text` typed into it a character at a time, as keys would, over the
    /// chosen part; the field is left open.
    func debugType(_ i: Int, _ text: String) {
        beginRename(i)
        guard let editor = renaming?.field.currentEditor() as? NSTextView else { return }
        for c in text { editor.insertText(String(c), replacementRange: editor.selectedRange()) }
    }

    /// Debug: the name being typed for a tab, and the part of it chosen.
    var renameSummary: String? {
        guard let (i, field) = renaming else { return nil }
        let chosen = field.currentEditor().map { (field.stringValue as NSString).substring(with: $0.selectedRange) } ?? ""
        return "\(i + 1): \(field.stringValue) [\(chosen)]"
    }

    @objc private func menuCopyPath(_ sender: NSMenuItem) {
        guard tabs.indices.contains(sender.tag), let path = tabs[sender.tag].path else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }
    @objc private func menuReveal(_ sender: NSMenuItem) {
        guard tabs.indices.contains(sender.tag), let path = tabs[sender.tag].path else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    /// Debug: the pointer over a tab, as if the mouse were there.
    func debugHover(_ index: Int) {
        hover = tabs.indices.contains(index) ? index : nil
        canvas.needsDisplay = true
    }

    /// Debug: each tab's tooltip, asked for as the pointer resting on the tab would ask; "-" where no tooltip area is.
    var tipSummary: String {
        tabs.indices.map { i in
            let f = frame(of: i)
            guard f.midX >= 0, f.midX < room else { return "-" }
            return view(self, stringForToolTip: 0, point: convert(NSPoint(x: f.midX, y: tall / 2), from: canvas), userData: nil)
        }.joined(separator: " | ")
    }

    /// Debug: what the strip shows.
    var summary: String {
        tabs.enumerated().map { i, t in (i == selected ? "[" : "") + (t.dirty ? "•" : "") + t.title + (t.detail.map { " — " + $0 } ?? "") + (t.preview ? "~" : "") + (t.outside ? " ↗" : "") + (i == selected ? "]" : "") }.joined(separator: " | ")
    }
}
