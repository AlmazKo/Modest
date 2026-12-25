import AppKit

private enum Section: Int, CaseIterable {
    case general, editor, keymap

    var title: String {
        switch self {
        case .general: String(localized: .settingsGeneral)
        case .editor: String(localized: .settingsEditor)
        case .keymap: String(localized: .settingsKeymap)
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .editor: "square.and.pencil"
        case .keymap: "keyboard"
        }
    }

    var tint: NSColor {
        switch self {
        case .general: .systemGray
        case .editor: .systemBlue
        case .keymap: .systemPurple
        }
    }
}

/// The two surfaces of a settings pane, defined outright: system colours for these are both white in light mode.
private enum Surface {
    static func dynamic(light: CGFloat, dark: CGFloat) -> NSColor {
        NSColor(name: nil) { NSColor(white: $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light, alpha: 1) }
    }
    static let sheet = dynamic(light: 1.0, dark: 0.11)
    static let card = dynamic(light: 0.965, dark: 0.16)
}

/// A plain filled view whose colour follows the appearance.
private final class Fill: NSView {
    private let color: NSColor
    private let radius: CGFloat

    init(_ color: NSColor, radius: CGFloat = 0) {
        self.color = color
        self.radius = radius
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = color.cgColor
        layer?.cornerRadius = radius
    }
}

/// A scrolling column of islands, laid out by hand on one margin; the window's width is fixed, so frames are final.
private class Pane: NSView {
    static let width: CGFloat = 580, margin: CGFloat = 24, cardWidth = width - 2 * margin, rowHeight: CGFloat = 37, inset: CGFloat = 10   // as System Settings measures
    private var y: CGFloat = 12
    override var isFlipped: Bool { true }

    func groupTitle(_ text: String) {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.frame = NSRect(x: Pane.margin + Pane.inset, y: y + 8, width: Pane.cardWidth, height: 17)
        addSubview(label)
        y += 31
    }

    func island(_ rows: [NSView]) {
        let card = Fill(Surface.card, radius: 10)
        card.frame = NSRect(x: Pane.margin, y: y, width: Pane.cardWidth, height: CGFloat(rows.count) * Pane.rowHeight)
        addSubview(card)
        for (i, row) in rows.enumerated() {
            // Rows are not flipped inside the (unflipped) card: the first row is the top one.
            row.frame = NSRect(x: 0, y: card.frame.height - CGFloat(i + 1) * Pane.rowHeight, width: Pane.cardWidth, height: Pane.rowHeight)
            card.addSubview(row)
            if i > 0 {
                // A hairline, short of both edges of the card: where the rows' own contents begin and end.
                let line = Fill(.separatorColor)
                line.frame = NSRect(x: Pane.inset, y: row.frame.maxY, width: Pane.cardWidth - 2 * Pane.inset, height: 0.5)
                card.addSubview(line)
            }
        }
        y += card.frame.height + 12
    }

    /// The explanation of the island above it.
    func caption(_ text: String) {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        let w = Pane.cardWidth - 2 * Pane.inset
        label.preferredMaxLayoutWidth = w
        let h = label.sizeThatFits(NSSize(width: w, height: 1000)).height
        label.frame = NSRect(x: Pane.margin + Pane.inset, y: y - 6, width: w, height: h)
        addSubview(label)
        y += h + 8
    }

    func refresh() {}

    func finish() { frame = NSRect(x: 0, y: 0, width: Pane.width, height: y + 6) }

    static func numberRow(_ title: String, _ field: SettingNumberField, unit: String = String(localized: .settingsPointUnit)) -> NSView {
        let group = NSView(frame: NSRect(x: 0, y: 0, width: field.frame.width + 22, height: field.frame.height))
        let suffix = NSTextField(labelWithString: unit)
        suffix.textColor = .secondaryLabelColor
        suffix.sizeToFit()
        suffix.frame.origin = NSPoint(x: field.frame.maxX + 6, y: (group.frame.height - suffix.frame.height) / 2)
        field.setAccessibilityLabel(title)
        field.toolTip = "\(field.range.lowerBound)–\(field.range.upperBound) \(unit)"
        group.addSubview(field)
        group.addSubview(suffix)
        return row(title, group)
    }

    static func row(_ title: String, _ control: NSView) -> NSView {
        let row = NSView()
        let label = NSTextField(labelWithString: title)
        label.sizeToFit()
        label.frame.origin = NSPoint(x: inset, y: (rowHeight - label.frame.height) / 2)
        if let toggle = control as? NSSwitch { toggle.controlSize = .mini; toggle.sizeToFit() }
        if control.frame.width == 0 { (control as? NSControl)?.sizeToFit() }
        // What is seen of the control ends where the dividers do: a switch's frame is wider than its drawing.
        let slack = control is NSSwitch ? max(0, (control.frame.width - 36) / 2) : 0   // (the mini switch is drawn 36 points wide, centred)
        control.frame.origin = NSPoint(x: cardWidth - inset - control.frame.width + slack, y: (rowHeight - control.frame.height) / 2)
        row.addSubview(label)
        row.addSubview(control)
        return row
    }
}

/// Keep partial input such as "13," editable. Check the range only when applying the value.
private final class NumberInput: Formatter {
    let fractionDigits: Int

    init(fractionDigits: Int) {
        self.fractionDigits = fractionDigits
        super.init()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func string(for obj: Any?) -> String? { obj as? String }

    override func getObjectValue(_ obj: AutoreleasingUnsafeMutablePointer<AnyObject?>?, for string: String,
                                 errorDescription error: AutoreleasingUnsafeMutablePointer<NSString?>?) -> Bool {
        obj?.pointee = string as NSString
        return true
    }

    func allows(_ text: String) -> Bool {
        let parts = text.split(omittingEmptySubsequences: false) { $0 == "." || $0 == "," }
        guard parts.count == 1 || (parts.count == 2 && fractionDigits > 0 && parts[1].count <= fractionDigits) else { return false }
        return parts.allSatisfy { $0.utf8.allSatisfy { (48...57).contains($0) } }
    }

    override func isPartialStringValid(_ partialString: String, newEditingString newString: AutoreleasingUnsafeMutablePointer<NSString?>?,
                                       errorDescription error: AutoreleasingUnsafeMutablePointer<NSString?>?) -> Bool {
        allows(partialString)
    }
}

/// Typing applies on Return or focus loss. Arrow keys apply immediately and keep the field active.
final class SettingNumberField: NSTextField, NSTextFieldDelegate {
    enum Kind {
        case fontSize, rowSpacing, lineSpacing

        var step: Double {
            switch self {
            case .fontSize: 0.5
            case .rowSpacing: 1
            case .lineSpacing: 0.1
            }
        }

        var fractionDigits: Int {
            switch self {
            case .fontSize: 1
            case .rowSpacing: 0
            case .lineSpacing: .max
            }
        }
    }

    let range: ClosedRange<Int>
    private let input: NumberInput
    private let step: Double
    private let read: () -> Double
    private let write: (Double) -> Void

    init(_ range: ClosedRange<Int>, kind: Kind = .fontSize, read: @escaping () -> Double, write: @escaping (Double) -> Void) {
        self.range = range
        input = NumberInput(fractionDigits: kind.fractionDigits)
        step = kind.step
        self.read = read
        self.write = write
        super.init(frame: NSRect(x: 0, y: 0, width: 58, height: 22))
        alignment = .right
        usesSingleLineMode = true
        bezelStyle = .roundedBezel
        formatter = input
        delegate = self
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    private var display: String { read().formatted(.number.grouping(.never)) }

    func refresh() {
        guard currentEditor() == nil else { return }
        stringValue = display
    }

    private func parse(_ string: String) -> Double? {
        let text = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard input.allows(text), let value = Double(text.replacingOccurrences(of: ",", with: ".")),
              value >= Double(range.lowerBound), value <= Double(range.upperBound) else { return nil }
        return value
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        if let value = parse(stringValue), value != read() { write(value) }
        stringValue = display
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
            let value = parse(textView.string) ?? read()
            let delta = selector == #selector(NSResponder.moveUp(_:)) ? step : -step
            let next = min(Double(range.upperBound), max(Double(range.lowerBound), value + delta))
            if next != read() { write(next) }
            textView.string = display
            textView.selectAll(nil)
        case #selector(NSResponder.cancelOperation(_:)):
            abortEditing()
            refresh()
        default: return false
        }
        return true
    }
}

/// A choice as System Settings shows one: the value in plain text, then its arrows on a small disc — no box
/// round the two. The menu is the pop-up button's own; only the drawing is ours.
private final class ValuePopUp: NSPopUpButton {
    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 220, height: 24), pullsDown: false)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
    override var isFlipped: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let side: CGFloat = 19
        let disc = NSRect(x: bounds.maxX - side, y: (bounds.height - side) / 2, width: side, height: side)
        NSColor.labelColor.withAlphaComponent(isEnabled ? 0.08 : 0.04).setFill()
        NSBezierPath(ovalIn: disc).fill()
        let ink = isEnabled ? NSColor.labelColor : NSColor.tertiaryLabelColor
        if let arrows = NSImage(systemSymbolName: "chevron.up.chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9, weight: .bold).applying(.init(paletteColors: [ink]))) {
            let size = arrows.size
            arrows.draw(in: NSRect(x: disc.midX - size.width / 2, y: disc.midY - size.height / 2, width: size.width, height: size.height))
        }
        let title = NSAttributedString(string: titleOfSelectedItem ?? "", attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize), .foregroundColor: ink])
        let size = title.size()
        title.draw(at: NSPoint(x: disc.minX - 8 - size.width, y: (bounds.height - size.height) / 2))
    }
}

/// Shows a command's shortcut; click it and the next key combination becomes the binding.
private final class ShortcutButton: NSButton {
    var onRecord: ((Shortcut?) -> Void)?
    private var recording = false { didSet { needsDisplay = true } }
    private var shortcut: Shortcut?

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 150, height: 24))
        bezelStyle = .rounded
        target = self
        action = #selector(startRecording)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ s: Shortcut?) {
        shortcut = s
        recording = false
        title = s?.display ?? String(localized: .settingsNone)
        contentTintColor = s == nil ? .tertiaryLabelColor : nil
    }

    @objc private func startRecording() {
        recording = true
        title = String(localized: .settingsCapture)
        window?.makeFirstResponder(self)
    }

    override var acceptsFirstResponder: Bool { true }
    override func resignFirstResponder() -> Bool {
        if recording { show(shortcut) }
        return super.resignFirstResponder()
    }

    /// ⌘ combinations arrive here before the main menu sees them, so recording ⌘D does not duplicate a line.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        record(event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        if recording { record(event) } else { super.keyDown(with: event) }
    }

    private func record(_ event: NSEvent) {
        guard let s = Shortcut(event: event) else { return }
        let bare = s.modifiers.isEmpty
        if bare && s.key == "\u{1B}" { show(shortcut); return }           // Esc: leave it as it was
        if bare && s.key == "\u{8}" { onRecord?(nil); return }            // ⌫: no shortcut
        guard s.isBindable else { NSSound.beep(); return }
        onRecord?(s)
    }
}

private final class KeymapPane: Pane {
    private var buttons = [Command: ShortcutButton]()
    private let chosen = ValuePopUp()
    private var duplicate = NSButton(), remove = NSButton(), reset = NSButton()

    init() {
        super.init(frame: .zero)
        chosen.target = self
        chosen.action = #selector(choose)
        duplicate = NSButton(title: String(localized: .settingsKeymapDuplicate), target: self, action: #selector(duplicateKeymap))
        remove = NSButton(title: String(localized: .settingsKeymapDelete), target: self, action: #selector(deleteKeymap))
        reset = NSButton(title: String(localized: .settingsRestoreDefaults), target: self, action: #selector(restoreDefaults))
        let actions = NSView()
        var x: CGFloat = 0
        for button in [duplicate, remove, reset] {
            button.bezelStyle = .rounded
            button.sizeToFit()
            button.frame.origin = NSPoint(x: x, y: 0)
            actions.addSubview(button)
            x = button.frame.maxX + 6
        }
        actions.frame.size = NSSize(width: x - 6, height: reset.frame.height)
        island([Pane.row(String(localized: .settingsKeymap), chosen), Pane.row("", actions)])
        caption(String(localized: .settingsShortcutsHelp))
        for group in Command.groups {
            groupTitle(group.title)
            island(group.commands.map { command in
                let button = ShortcutButton()
                button.onRecord = { [weak self] s in
                    Keymap.current.set(s, for: command)
                    self?.refresh()
                }
                buttons[command] = button
                return Pane.row(command.title, button)
            })
        }
        finish()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func refresh() {
        let menu = NSMenu()
        func add(_ title: String, _ id: String) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.representedObject = id
            menu.addItem(item)
        }
        for map in Keymap.builtIn { add(map.name, map.id) }
        let own = Keymap.ownNames
        if !own.isEmpty { menu.addItem(.separator()) }
        for name in own { add(name, name) }
        chosen.menu = menu
        chosen.selectItem(at: chosen.indexOfItem(withRepresentedObject: Keymap.current.id))
        chosen.needsDisplay = true
        remove.isEnabled = Keymap.current.isOwn
        for (command, button) in buttons { button.show(Keymap.current[command]) }
    }

    @objc private func choose() {
        guard let id = chosen.selectedItem?.representedObject as? String else { return }
        Keymap.choose(id)
        refresh()
    }

    /// As IDEA's Duplicate…: a set of one's own begins as a copy of the one shown.
    @objc private func duplicateKeymap() {
        let name = String(localized: .settingsKeymapCopyName(Keymap.current.name))
        guard let typed = Popup.Question.prompt(String(localized: .settingsKeymapNameQuestion), value: name, confirm: String(localized: .actionCreate),
                                                under: duplicate.bounds, of: duplicate) else { return }
        if !Keymap.duplicate(as: typed) { NSSound.beep() }
        refresh()
    }

    @objc private func deleteKeymap() {
        guard Popup.Question.choose(String(localized: .settingsKeymapDeleteQuestion(Keymap.current.name)),
                                    answers: [.init(String(localized: .actionDelete))], under: remove.bounds, of: remove) == 0 else { return }
        Keymap.removeCurrent()
        refresh()
    }

    @objc private func restoreDefaults() {
        guard Popup.Question.choose(String(localized: .settingsResetQuestion), detail: String(localized: .settingsRestoreWarning(Keymap.builtIn(Keymap.current.base).name)),
                                    answers: [.init(String(localized: .actionRestore))], under: reset.bounds, of: reset) == 0 else { return }
        Keymap.current.resetToDefaults()
        refresh()
    }
}

private final class GeneralPane: Pane {
    private let mode = ValuePopUp()
    private let theme = ValuePopUp()
    private let pageSize = SettingNumberField(Settings.pageSizes, read: { Settings.pageSize }, write: { Settings.pageSize = $0 })
    private let treeSize = SettingNumberField(Settings.treeSizes, read: { Settings.treeSize }, write: { Settings.treeSize = $0 })
    private let treeSpacing = SettingNumberField(Settings.treeSpacings, kind: .rowSpacing, read: { Double(Settings.treeSpacing) }, write: { Settings.treeSpacing = Int($0) })
    private let treeGuides = NSSwitch()
    private let tabIcons = NSSwitch()
    private let tabExtensions = NSSwitch()
    private let terminal = ValuePopUp()

    init() {
        super.init(frame: .zero)
        mode.addItems(withTitles: [String(localized: .settingsSystem), String(localized: .settingsLight), String(localized: .settingsDark)])
        theme.addItems(withTitles: Theme.families)
        terminal.addItem(withTitle: String(localized: .settingsDefaultTerminal(Runner.standard.map(Runner.name) ?? "Terminal")))
        terminal.menu?.addItem(.separator())
        for app in Runner.installed {
            terminal.addItem(withTitle: app.name)
            terminal.lastItem?.representedObject = app.id
        }
        for control in [mode, theme, terminal] {
            control.target = self
            control.action = #selector(changed)
        }
        for toggle in [treeGuides, tabIcons, tabExtensions] {
            toggle.target = self
            toggle.action = #selector(toggled)
        }

        island([
            Pane.row(String(localized: .settingsAppearance), mode),
            Pane.row(String(localized: .settingsTheme), theme),
            Pane.numberRow(String(localized: .settingsPageSize), pageSize)
        ])
        caption(String(localized: .settingsThemeHelp))
        groupTitle(String(localized: .settingsFileTree))
        island([
            Pane.numberRow(String(localized: .settingsTreeSize), treeSize),
            Pane.numberRow(String(localized: .settingsRowSpacing), treeSpacing),
            Pane.row(String(localized: .settingsTreeGuides), treeGuides)
        ])
        groupTitle(String(localized: .settingsFileTabs))
        island([
            Pane.row(String(localized: .settingsIconsInTabs), tabIcons),
            Pane.row(String(localized: .settingsExtensionsInTabs), tabExtensions)
        ])
        groupTitle(String(localized: .commandRun))
        island([Pane.row(String(localized: .settingsTerminal), terminal)])
        caption(String(localized: .settingsTerminalHelp))
        finish()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func refresh() {
        mode.selectItem(at: Settings.Appearance.allCases.firstIndex(of: Settings.appearance) ?? 0)
        theme.selectItem(withTitle: Settings.themeFamily)
        pageSize.refresh()
        treeSize.refresh()
        treeSpacing.refresh()
        treeGuides.state = Settings.treeGuides ? .on : .off
        tabIcons.state = Settings.tabIcons ? .on : .off
        tabExtensions.state = Settings.tabExtensions ? .on : .off
        terminal.selectItem(at: Settings.runTerminal.isEmpty ? 0 : terminal.itemArray.firstIndex { $0.representedObject as? String == Settings.runTerminal } ?? 0)
    }

    @objc private func toggled(_ sender: NSSwitch) {
        if sender === treeGuides { Settings.treeGuides = sender.state == .on }
        if sender === tabIcons { Settings.tabIcons = sender.state == .on }
        if sender === tabExtensions { Settings.tabExtensions = sender.state == .on }
    }

    @objc private func changed(_ sender: NSPopUpButton) {
        if sender === mode { Settings.appearance = Settings.Appearance.allCases[sender.indexOfSelectedItem] }
        if sender === theme { Settings.themeFamily = sender.titleOfSelectedItem ?? "IDEA" }
        if sender === terminal { Settings.runTerminal = sender.selectedItem?.representedObject as? String ?? "" }
    }
}

private final class EditorPane: Pane {
    private let font = ValuePopUp()
    private let weight = ValuePopUp()
    private let bold = ValuePopUp()
    private var weightsOf: String?   // the family the two weight menus list
    private let size = SettingNumberField(Settings.fontSizes, read: { Settings.fontSize }, write: { Settings.fontSize = $0 })
    private let spacing = SettingNumberField(Settings.lineSpacings, kind: .lineSpacing, read: { Settings.lineSpacing }, write: { Settings.lineSpacing = $0 })
    private let ligatures = NSSwitch()
    private let invisibles = NSSwitch()
    private let whitespace = ValuePopUp()
    private let caret = ValuePopUp()
    private let endings = NSSwitch()
    private let errors = NSSwitch()
    private let autosave = NSSwitch()
    private let foldImports = NSSwitch()
    private let foldComments = NSSwitch()

    init() {
        super.init(frame: .zero)
        // Enumerating fonts is slow; it happens here, when the pane is first opened, not at launch.
        let names = NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []
        font.addItem(withTitle: String(localized: .settingsDefaultFont(CTFontCopyFamilyName(Settings.font(family: "", size: 12)) as String)))
        font.menu?.addItem(.separator())
        font.addItems(withTitles: Set(names.compactMap { NSFont(name: $0, size: 12)?.familyName }).sorted())
        caret.addItems(withTitles: [String(localized: .settingsCaretBar), String(localized: .settingsCaretUnderline), String(localized: .settingsCaretBlock)])
        whitespace.addItems(withTitles: [String(localized: .settingsAllSpaces), String(localized: .settingsSelectedSpaces), String(localized: .settingsTrailingSpaces)])
        for control in [font, weight, bold, caret, whitespace] {
            control.target = self
            control.action = #selector(changed)
        }
        for toggle in [ligatures, invisibles, endings, errors, autosave, foldImports, foldComments] {
            toggle.target = self
            toggle.action = #selector(toggled)
        }

        island([
            Pane.row(String(localized: .settingsFont), font),
            Pane.numberRow(String(localized: .settingsSize), size),
            Pane.row(String(localized: .settingsMainWeight), weight),
            Pane.row(String(localized: .settingsBoldWeight), bold),
            Pane.numberRow(String(localized: .settingsLineSpacing), spacing, unit: "×"),
            Pane.row(String(localized: .settingsLigatures), ligatures)
        ])
        caption(String(localized: .settingsFontHelp))
        island([
            Pane.row(String(localized: .settingsCaret), caret),
            Pane.row(String(localized: .commandToggleInvisibles), invisibles),
            Pane.row(String(localized: .settingsSpaces), whitespace),
            Pane.row(String(localized: .settingsLineEndings), endings)
        ])
        caption(String(localized: .settingsInvisiblesHelp))
        island([Pane.row(String(localized: .commandToggleSyntaxErrors), errors)])
        caption(String(localized: .settingsSyntaxHelp))
        island([Pane.row(String(localized: .settingsAutosave), autosave)])
        caption(String(localized: .settingsAutosaveHelp))
        groupTitle(String(localized: .settingsFoldByDefault))
        island([
            Pane.row(String(localized: .settingsImports), foldImports),
            Pane.row(String(localized: .settingsComments), foldComments)
        ])
        caption(String(localized: .settingsFoldHelp))
        finish()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func refresh() {
        if Settings.fontFamily.isEmpty { font.selectItem(at: 0) } else { font.selectItem(withTitle: Settings.fontFamily) }
        refreshWeights()
        size.refresh()
        spacing.refresh()
        ligatures.state = Settings.ligatures ? .on : .off
        invisibles.state = Settings.showInvisibles ? .on : .off
        whitespace.selectItem(at: Settings.Whitespace.allCases.firstIndex(of: Settings.whitespace) ?? 0)
        caret.selectItem(at: Settings.Caret.allCases.firstIndex(of: Settings.caret) ?? 0)
        endings.state = Settings.showLineEndings ? .on : .off
        errors.state = Settings.syntaxErrors ? .on : .off
        autosave.state = Settings.autosave ? .on : .off
        foldImports.state = Settings.foldImports ? .on : .off
        foldComments.state = Settings.foldComments ? .on : .off
    }

    /// The upright faces of the family in use, lightest first; Bold Weight offers those heavier than the main one.
    private func refreshWeights() {
        let regular = Settings.font(family: Settings.fontFamily, size: 12)
        let family = CTFontCopyFamilyName(regular) as String
        if weightsOf != family {
            weightsOf = family
            let members = (NSFontManager.shared.availableMembers(ofFontFamily: family) ?? []).compactMap { m -> (name: String, style: String, weight: CGFloat)? in
                guard let name = m[0] as? String, let style = m[1] as? String, let traits = m[3] as? UInt, traits & NSFontTraitMask.italicFontMask.rawValue == 0 else { return nil }
                // The name CoreText knows the face by, which for an instance of a variable font is not the listed one.
                let face = CTFontCreateWithName(name as CFString, 12, nil)
                return (CTFontCopyPostScriptName(face) as String, style, Settings.weight(face))
            }.sorted { $0.weight < $1.weight }
            for menu in [weight, bold] {
                menu.removeAllItems()
                for m in members {
                    menu.addItem(withTitle: m.style)
                    menu.lastItem?.representedObject = m.name
                    menu.lastItem?.tag = Int((m.weight * 1000).rounded())
                }
            }
            bold.insertItem(withTitle: String(localized: .settingsAutomatic), at: 0)
            bold.menu?.insertItem(.separator(), at: 1)
        }
        let fonts = Settings.fonts(family: Settings.fontFamily, face: Settings.fontFace, bold: Settings.fontBoldFace, size: 12)
        func select(_ menu: NSPopUpButton, _ font: CTFont) {
            let name = CTFontCopyPostScriptName(font) as String
            if let i = menu.itemArray.firstIndex(where: { $0.representedObject as? String == name }) { menu.selectItem(at: i) }
        }
        select(weight, fonts[0])
        let main = Int((Settings.weight(fonts[0]) * 1000).rounded())
        for item in bold.itemArray where item.representedObject != nil { item.isHidden = item.tag <= main }
        if Settings.fontBoldFace.isEmpty { bold.selectItem(at: 0) } else { select(bold, fonts[1]) }
        weight.isEnabled = weight.numberOfItems > 1
        bold.isEnabled = bold.itemArray.contains { $0.representedObject != nil && !$0.isHidden }
    }

    @objc private func toggled(_ sender: NSSwitch) {
        if sender === ligatures { Settings.ligatures = sender.state == .on }
        if sender === invisibles { Settings.showInvisibles = sender.state == .on }
        if sender === endings { Settings.showLineEndings = sender.state == .on }
        if sender === errors { Settings.syntaxErrors = sender.state == .on }
        if sender === autosave { Settings.autosave = sender.state == .on }
        if sender === foldImports { Settings.foldImports = sender.state == .on }
        if sender === foldComments { Settings.foldComments = sender.state == .on }
    }

    @objc private func changed(_ sender: NSPopUpButton) {
        if sender === font { Settings.fontFamily = sender.indexOfSelectedItem == 0 ? "" : sender.titleOfSelectedItem ?? "" }
        if sender === weight { Settings.fontFace = sender.selectedItem?.representedObject as? String ?? "" }
        if sender === bold { Settings.fontBoldFace = sender.selectedItem?.representedObject as? String ?? "" }
        if sender === caret { Settings.caret = Settings.Caret.allCases[sender.indexOfSelectedItem] }
        if sender === whitespace { Settings.whitespace = Settings.Whitespace.allCases[sender.indexOfSelectedItem] }
    }
}

/// Sidebar of sections on the left, the chosen pane on the right; the section names itself in the title bar.
final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    static let shared = SettingsWindowController()

    private let table = NSTableView()
    private let content = Fill(Surface.sheet)
    private var panes = [Section: NSScrollView]()
    private weak var currentPane: Pane?

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200 + Pane.width, height: 580),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.toolbar = NSToolbar(identifier: "settings")
        window.toolbarStyle = .unifiedCompact   // the bar only names the section: the tall one keeps half of itself empty under the name
        super.init(window: window)
        window.delegate = self

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("section"))
        column.width = 180
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .sourceList
        table.rowHeight = 32
        table.dataSource = self
        table.delegate = self
        let sidebarScroll = NSScrollView()
        sidebarScroll.documentView = table
        sidebarScroll.drawsBackground = false
        let sidebar = NSViewController()
        sidebar.view = sidebarScroll
        let main = NSViewController()
        main.view = content

        let split = NSSplitViewController()
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.canCollapse = false
        sidebarItem.minimumThickness = 200
        sidebarItem.maximumThickness = 200
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(NSSplitViewItem(viewController: main))
        window.contentViewController = split
        window.setContentSize(NSSize(width: 200 + Pane.width, height: 580))
        window.minSize = NSSize(width: window.frame.width, height: 360)
        window.maxSize = NSSize(width: window.frame.width, height: 10_000)
        window.center()

        table.reloadData()   // before selecting, or the selection lands on nothing
        table.selectRowIndexes([0], byExtendingSelection: false)
        select(.general)
        // The View menu also changes editor settings.
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: Settings.changed, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show() {
        currentPane?.refresh()
        window?.makeKeyAndOrderFront(nil)
    }

    @objc private func settingsChanged(_ notification: Notification) {
        currentPane?.refresh()
    }

    func windowWillClose(_ notification: Notification) {
        window?.makeFirstResponder(nil)
    }

    private func select(_ section: Section) {
        if panes[section] == nil {
            let scroll = NSScrollView(frame: content.bounds)
            scroll.autoresizingMask = [.width, .height]
            scroll.hasVerticalScroller = true
            scroll.drawsBackground = false
            scroll.documentView = switch section {
            case .general: GeneralPane()
            case .editor: EditorPane()
            case .keymap: KeymapPane()
            }
            content.addSubview(scroll)
            panes[section] = scroll
        }
        guard let pane = panes[section]?.documentView as? Pane, pane !== currentPane else { return }
        if window?.firstResponder is NSTextView { window?.makeFirstResponder(nil) }
        currentPane = pane
        pane.refresh()
        for (s, scroll) in panes { scroll.isHidden = s != section }
        window?.title = section.title
    }

    /// Debug hook: picks a section as a click in the sidebar would.
    func selectRow(_ row: Int) {
        table.selectRowIndexes([row], byExtendingSelection: false)
        if let section = Section(rawValue: row) { select(section) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { Section.allCases.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let section = Section(rawValue: row)!
        let cell = NSTableCellView()
        let badge = Fill(section.tint, radius: 5)
        badge.frame = NSRect(x: 4, y: 6, width: 20, height: 20)
        let icon = NSImageView(image: NSImage(systemSymbolName: section.symbol, accessibilityDescription: nil)!)
        icon.contentTintColor = .white
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        icon.frame = badge.bounds
        badge.addSubview(icon)
        let label = NSTextField(labelWithString: section.title)
        label.frame = NSRect(x: 32, y: 7, width: 150, height: 18)
        cell.addSubview(badge)
        cell.addSubview(label)
        cell.textField = label
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if let section = Section(rawValue: table.selectedRow) { select(section) }
    }
}
