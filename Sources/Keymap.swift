import AppKit

/// Everything the user can trigger from the keyboard. The menu is built from this list and a Keymap gives
/// each command its shortcut, so a different keymap is just another table.
enum Command: String, CaseIterable {
    case newFile, openFile, save, saveAs, revert, revealInFinder, run, closeWindow
    case undo, redo, cut, copy, paste, selectAll, addNextOccurrence, unselectOccurrence, selectAllOccurrences
    case duplicateLine, deleteLine, moveLineUp, moveLineDown, moveStatementUp, moveStatementDown, startNewLine, startNewLineBefore, joinLines
    case toggleComment, toggleBlockComment, toggleCase, reformat, extendSelection, shrinkSelection
    case find, replace, findNext, findPrevious, findInFiles, matchCase, words, regex
    case goToFile, goToLine, fileStructure, goToDeclaration, back, forward, lastEditLocation, matchingBrace, blockStart, blockEnd, nextChange, previousChange, nextConflict, previousConflict, nextError, previousError
    case toggleSidebar, toggleWrap, toggleLineNumbers, toggleInvisibles, toggleMinimap, toggleStatusBar, toggleSyntaxErrors, toggleRenderMarkdown, toggleSideBySide, zoomIn, zoomOut, zoomReset
    case foldCollapse, foldExpand, foldCollapseAll, foldExpandAll
    // IDEA's Select Tab #1…#9 and Select the Last Tab. It gives them no shortcut of its own, and neither do we.
    case tab1, tab2, tab3, tab4, tab5, tab6, tab7, tab8, tab9, lastTab

    /// How the settings window groups them.
    static let groups: [(title: String, commands: [Command])] = [
        (String(localized: .menuFile), [.newFile, .openFile, .save, .saveAs, .revert, .revealInFinder, .run, .closeWindow]),
        (String(localized: .menuEdit), [.undo, .redo, .cut, .copy, .paste, .selectAll, .addNextOccurrence, .unselectOccurrence, .selectAllOccurrences]),
        (String(localized: .menuLines), [.duplicateLine, .deleteLine, .moveLineUp, .moveLineDown, .moveStatementUp, .moveStatementDown,
                   .startNewLine, .startNewLineBefore, .joinLines, .toggleComment, .toggleBlockComment, .toggleCase, .reformat, .extendSelection, .shrinkSelection]),
        (String(localized: .menuFind), [.find, .replace, .findNext, .findPrevious, .findInFiles, .matchCase, .words, .regex]),
        (String(localized: .menuNavigate), [.goToFile, .goToLine, .fileStructure, .goToDeclaration, .back, .forward, .lastEditLocation, .matchingBrace, .blockStart, .blockEnd,
                      .nextChange, .previousChange, .nextConflict, .previousConflict, .nextError, .previousError]),
        (String(localized: .menuView), [.toggleSidebar, .toggleWrap, .toggleLineNumbers, .toggleInvisibles, .toggleMinimap, .toggleStatusBar, .toggleSyntaxErrors, .toggleRenderMarkdown, .toggleSideBySide, .zoomIn, .zoomOut, .zoomReset,
                  .foldCollapse, .foldExpand, .foldCollapseAll, .foldExpandAll]),
        (String(localized: .menuTabs), [.tab1, .tab2, .tab3, .tab4, .tab5, .tab6, .tab7, .tab8, .tab9, .lastTab]),
    ]

    var title: String {
        switch self {
        case .newFile: return String(localized: .commandNewFile)
        case .openFile: return String(localized: .actionOpen)
        case .save: return String(localized: .actionSave)
        case .saveAs: return String(localized: .commandSaveAs)
        case .revert: return String(localized: .commandRevert)
        case .revealInFinder: return String(localized: .commandRevealInFinder)
        case .run: return String(localized: .commandRun)
        case .closeWindow: return String(localized: .actionClose)
        case .undo: return String(localized: .commandUndo)
        case .redo: return String(localized: .commandRedo)
        case .cut: return String(localized: .commandCut)
        case .copy: return String(localized: .actionCopy)
        case .paste: return String(localized: .commandPaste)
        case .selectAll: return String(localized: .commandSelectAll)
        case .duplicateLine: return String(localized: .commandDuplicateLine)
        case .deleteLine: return String(localized: .commandDeleteLine)
        case .moveLineUp: return String(localized: .commandMoveLineUp)
        case .moveLineDown: return String(localized: .commandMoveLineDown)
        case .moveStatementUp: return String(localized: .commandMoveStatementUp)
        case .moveStatementDown: return String(localized: .commandMoveStatementDown)
        case .toggleBlockComment: return String(localized: .commandToggleBlockComment)
        case .startNewLine: return String(localized: .commandStartNewLine)
        case .startNewLineBefore: return String(localized: .commandStartNewLineBefore)
        case .joinLines: return String(localized: .commandJoinLines)
        case .toggleComment: return String(localized: .commandToggleComment)
        case .toggleCase: return String(localized: .commandToggleCase)
        case .reformat: return String(localized: .commandReformat)
        case .extendSelection: return String(localized: .commandExtendSelection)
        case .shrinkSelection: return String(localized: .commandShrinkSelection)
        case .addNextOccurrence: return String(localized: .commandAddNextOccurrence)
        case .unselectOccurrence: return String(localized: .commandUnselectOccurrence)
        case .selectAllOccurrences: return String(localized: .commandSelectAllOccurrences)
        case .find: return String(localized: .commandFind)
        case .replace: return String(localized: .commandReplace)
        case .findNext: return String(localized: .commandFindNext)
        case .findPrevious: return String(localized: .commandFindPrevious)
        case .findInFiles: return String(localized: .commandFindInFiles)
        case .goToFile: return String(localized: .commandGoToFile)
        case .matchCase: return String(localized: .commandMatchCase)
        case .words: return String(localized: .commandWords)
        case .regex: return String(localized: .commandRegex)
        case .goToLine: return String(localized: .commandGoToLine)
        case .fileStructure: return String(localized: .commandFileStructure)
        case .goToDeclaration: return String(localized: .commandGoToDeclaration)
        case .back: return String(localized: .commandBack)
        case .forward: return String(localized: .commandForward)
        case .lastEditLocation: return String(localized: .commandLastEditLocation)
        case .matchingBrace: return String(localized: .commandMatchingBrace)
        case .blockStart: return String(localized: .commandBlockStart)
        case .blockEnd: return String(localized: .commandBlockEnd)
        case .nextChange: return String(localized: .commandNextChange)
        case .nextConflict: return String(localized: .commandNextConflict)
        case .previousChange: return String(localized: .commandPreviousChange)
        case .previousConflict: return String(localized: .commandPreviousConflict)
        case .nextError: return String(localized: .commandNextError)
        case .previousError: return String(localized: .commandPreviousError)
        case .toggleSyntaxErrors: return String(localized: .commandToggleSyntaxErrors)
        case .toggleSidebar: return String(localized: .commandToggleSidebar)
        case .toggleSideBySide: return String(localized: .commandToggleSideBySide)
        case .toggleWrap: return String(localized: .commandToggleWrap)
        case .toggleLineNumbers: return String(localized: .commandToggleLineNumbers)
        case .toggleInvisibles: return String(localized: .commandToggleInvisibles)
        case .toggleMinimap: return String(localized: .commandToggleMinimap)
        case .toggleStatusBar: return String(localized: .commandToggleStatusBar)
        case .toggleRenderMarkdown: return String(localized: .commandToggleRenderMarkdown)
        case .zoomIn: return String(localized: .commandZoomIn)
        case .zoomOut: return String(localized: .commandZoomOut)
        case .zoomReset: return String(localized: .commandZoomReset)
        case .foldCollapse: return String(localized: .commandFoldCollapse)
        case .foldExpand: return String(localized: .commandFoldExpand)
        case .foldCollapseAll: return String(localized: .commandFoldCollapseAll)
        case .foldExpandAll: return String(localized: .commandFoldExpandAll)
        case .tab1: return String(localized: .commandTab1)
        case .tab2: return String(localized: .commandTab2)
        case .tab3: return String(localized: .commandTab3)
        case .tab4: return String(localized: .commandTab4)
        case .tab5: return String(localized: .commandTab5)
        case .tab6: return String(localized: .commandTab6)
        case .tab7: return String(localized: .commandTab7)
        case .tab8: return String(localized: .commandTab8)
        case .tab9: return String(localized: .commandTab9)
        case .lastTab: return String(localized: .commandLastTab)
        }
    }

    /// Sent down the responder chain: the editor implements the text commands, the app delegate the rest.
    var selector: Selector {
        switch self {
        case .newFile: return #selector(AppDelegate.newDocument(_:))
        case .openFile: return #selector(AppDelegate.openDocument(_:))
        case .save: return #selector(AppDelegate.saveDocument(_:))
        case .saveAs: return #selector(AppDelegate.saveDocumentAs(_:))
        case .revert: return #selector(AppDelegate.revertDocument(_:))
        case .revealInFinder: return #selector(AppDelegate.revealInFinder(_:))
        case .run: return #selector(AppDelegate.runFile(_:))
        case .closeWindow: return #selector(AppDelegate.closeTab(_:))
        case .undo: return #selector(EditorView.undo(_:))
        case .redo: return #selector(EditorView.redo(_:))
        case .cut: return #selector(EditorView.cut(_:))
        case .copy: return #selector(EditorView.copy(_:))
        case .paste: return #selector(EditorView.paste(_:))
        case .selectAll: return #selector(NSResponder.selectAll(_:))
        case .duplicateLine: return #selector(EditorView.duplicateLine(_:))
        case .deleteLine: return #selector(EditorView.deleteLine(_:))
        case .moveLineUp: return #selector(EditorView.moveLineUp(_:))
        case .moveLineDown: return #selector(EditorView.moveLineDown(_:))
        case .moveStatementUp: return #selector(EditorView.moveStatementUp(_:))
        case .moveStatementDown: return #selector(EditorView.moveStatementDown(_:))
        case .toggleBlockComment: return #selector(EditorView.toggleBlockComment(_:))
        case .startNewLine: return #selector(EditorView.startNewLine(_:))
        case .startNewLineBefore: return #selector(EditorView.startNewLineBefore(_:))
        case .joinLines: return #selector(EditorView.joinLines(_:))
        case .toggleComment: return #selector(EditorView.toggleComment(_:))
        case .toggleCase: return #selector(EditorView.toggleCase(_:))
        case .reformat: return #selector(EditorView.reformat(_:))
        case .extendSelection: return #selector(EditorView.extendSelection(_:))
        case .shrinkSelection: return #selector(EditorView.shrinkSelection(_:))
        case .addNextOccurrence: return #selector(EditorView.addNextOccurrence(_:))
        case .unselectOccurrence: return #selector(EditorView.unselectOccurrence(_:))
        case .selectAllOccurrences: return #selector(EditorView.selectAllOccurrences(_:))
        case .find: return #selector(AppDelegate.find(_:))
        case .replace: return #selector(AppDelegate.replace(_:))
        case .findNext: return #selector(AppDelegate.findNext(_:))
        case .findPrevious: return #selector(AppDelegate.findPrevious(_:))
        case .findInFiles: return #selector(AppDelegate.findInFiles(_:))
        case .goToFile: return #selector(AppDelegate.goToFile(_:))
        case .matchCase: return #selector(AppDelegate.toggleMatchCase(_:))
        case .words: return #selector(AppDelegate.toggleWords(_:))
        case .regex: return #selector(AppDelegate.toggleRegex(_:))
        case .goToLine: return #selector(AppDelegate.goToLine(_:))
        case .fileStructure: return #selector(AppDelegate.showOutline(_:))
        case .goToDeclaration: return #selector(EditorView.goToDeclaration(_:))
        case .back: return #selector(AppDelegate.navigateBack(_:))
        case .forward: return #selector(AppDelegate.navigateForward(_:))
        case .lastEditLocation: return #selector(EditorView.lastEditLocation(_:))
        case .matchingBrace: return #selector(EditorView.matchingBrace(_:))
        case .blockStart: return #selector(EditorView.blockStart(_:))
        case .blockEnd: return #selector(EditorView.blockEnd(_:))
        case .nextChange: return #selector(EditorView.nextChange(_:))
        case .nextConflict: return #selector(EditorView.nextConflict(_:))
        case .previousChange: return #selector(EditorView.previousChange(_:))
        case .previousConflict: return #selector(EditorView.previousConflict(_:))
        case .nextError: return #selector(EditorView.nextError(_:))
        case .previousError: return #selector(EditorView.previousError(_:))
        case .toggleSyntaxErrors: return #selector(AppDelegate.toggleSyntaxErrors(_:))
        case .toggleSidebar: return #selector(AppDelegate.toggleProjectFiles(_:))
        case .toggleSideBySide: return #selector(AppDelegate.toggleSideBySide(_:))
        case .toggleWrap: return #selector(AppDelegate.toggleSoftWrap(_:))
        case .toggleLineNumbers: return #selector(AppDelegate.toggleLineNumbers(_:))
        case .toggleInvisibles: return #selector(AppDelegate.toggleInvisibles(_:))
        case .toggleMinimap: return #selector(AppDelegate.toggleMinimap(_:))
        case .toggleStatusBar: return #selector(AppDelegate.toggleStatusBar(_:))
        case .toggleRenderMarkdown: return #selector(AppDelegate.toggleRenderMarkdown(_:))
        case .zoomIn: return #selector(EditorView.zoomIn(_:))
        case .zoomOut: return #selector(EditorView.zoomOut(_:))
        case .zoomReset: return #selector(EditorView.zoomReset(_:))
        case .foldCollapse: return #selector(EditorView.foldCollapse(_:))
        case .foldExpand: return #selector(EditorView.foldExpand(_:))
        case .foldCollapseAll: return #selector(EditorView.foldCollapseAll(_:))
        case .foldExpandAll: return #selector(EditorView.foldExpandAll(_:))
        case .tab1: return #selector(AppDelegate.selectTab1(_:))
        case .tab2: return #selector(AppDelegate.selectTab2(_:))
        case .tab3: return #selector(AppDelegate.selectTab3(_:))
        case .tab4: return #selector(AppDelegate.selectTab4(_:))
        case .tab5: return #selector(AppDelegate.selectTab5(_:))
        case .tab6: return #selector(AppDelegate.selectTab6(_:))
        case .tab7: return #selector(AppDelegate.selectTab7(_:))
        case .tab8: return #selector(AppDelegate.selectTab8(_:))
        case .tab9: return #selector(AppDelegate.selectTab9(_:))
        case .lastTab: return #selector(AppDelegate.selectLastTab(_:))
        }
    }
}

/// A key with modifiers, written "cmd+shift+z", "alt+shift+up", "cmd+backspace".
struct Shortcut: Hashable {
    /// As NSMenuItem.keyEquivalent wants it: a lower-case character or a function-key scalar.
    var key: String
    private var mods: UInt

    var modifiers: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: mods) }
    /// Without ⌘ or ⌃ a menu key equivalent would also fire while typing in a text field, so such
    /// shortcuts are left to the editor's keyDown.
    var worksFromMenu: Bool { !modifiers.isDisjoint(with: [.command, .control]) }

    private static let relevant: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
    private static let named: [String: String] = [
        "up": String(UnicodeScalar(NSUpArrowFunctionKey)!), "down": String(UnicodeScalar(NSDownArrowFunctionKey)!),
        "left": String(UnicodeScalar(NSLeftArrowFunctionKey)!), "right": String(UnicodeScalar(NSRightArrowFunctionKey)!),
        "return": "\r", "backspace": "\u{8}", "delete": String(UnicodeScalar(NSDeleteFunctionKey)!),
        "tab": "\t", "escape": "\u{1B}", "space": " ", "plus": "+",
    ].merging((1...12).map { ("f\($0)", String(UnicodeScalar(NSF1FunctionKey + $0 - 1)!)) }) { a, _ in a }

    init?(_ spec: String) {
        var flags: NSEvent.ModifierFlags = []
        var key: String?
        for part in spec.lowercased().split(separator: "+").map(String.init) {
            switch part {
            case "cmd": flags.insert(.command)
            case "alt": flags.insert(.option)
            case "ctrl": flags.insert(.control)
            case "shift": flags.insert(.shift)
            default: key = Shortcut.named[part] ?? (part.count == 1 ? part : nil)
            }
        }
        guard let key else { return nil }
        self.key = key
        mods = flags.rawValue
    }

    /// The same notation back, for storing a user's binding.
    var spec: String {
        let m = modifiers
        var parts = [String]()
        if m.contains(.control) { parts.append("ctrl") }
        if m.contains(.option) { parts.append("alt") }
        if m.contains(.shift) { parts.append("shift") }
        if m.contains(.command) { parts.append("cmd") }
        parts.append(Shortcut.named.first { $0.value == key }?.key ?? key)
        return parts.joined(separator: "+")
    }

    /// As menus show it: ⌃⌥⇧⌘ then the key.
    var display: String {
        let m = modifiers
        let symbols: [String: String] = ["up": "↑", "down": "↓", "left": "←", "right": "→", "return": "↩", "backspace": "⌫",
                                         "delete": "⌦", "tab": "⇥", "escape": "⎋", "space": String(localized: .keySpace), "plus": "+"]
        let name = Shortcut.named.first { $0.value == key }.map { symbols[$0.key] ?? $0.key.uppercased() } ?? key.uppercased()
        return (m.contains(.control) ? "⌃" : "") + (m.contains(.option) ? "⌥" : "") + (m.contains(.shift) ? "⇧" : "")
            + (m.contains(.command) ? "⌘" : "") + (name == "-" ? "−" : name)
    }

    static func display(key: String, modifiers: NSEvent.ModifierFlags) -> String {
        var s = Shortcut("a")!
        s.key = key
        s.mods = modifiers.intersection(relevant).rawValue
        return s.display
    }

    /// A shortcut worth binding: a modifier other than Shift, or a key that types nothing.
    var isBindable: Bool {
        !modifiers.isDisjoint(with: [.command, .control, .option]) || (key.unicodeScalars.first.map { $0.value >= 0xF700 || $0.value < 32 } ?? false)
    }

    init?(event: NSEvent) {
        guard var key = event.charactersIgnoringModifiers?.lowercased(), !key.isEmpty else { return nil }
        // "Ignoring modifiers" still applies Shift: ⇧[ arrives as "{". Undo that for punctuation only — for
        // arrows and the like the layout lookup below returns control codes, not the function-key character.
        if event.modifierFlags.contains(.shift), let c = key.unicodeScalars.first, c.value > 32, c.value < 127, !c.properties.isAlphabetic,
           let plain = event.characters(byApplyingModifiers: []), !plain.isEmpty {
            key = plain.lowercased()
        }
        if key == "\u{7F}" { key = "\u{8}" }   // the ⌫ key reports DEL
        if key == "\u{3}" { key = "\r" }       // keypad Enter
        self.key = key
        mods = event.modifierFlags.intersection(Shortcut.relevant).rawValue
    }
}

/// The active bindings: a built-in set — or one of the user's own, begun as a copy of a built-in one — plus the
/// changes made in the settings window, which are stored in defaults as command -> shortcut notation ("" for a
/// binding the user removed).
struct Keymap {
    static let changed = Notification.Name("ModestKeymapChanged")
    private static let chosenKey = "keymapName", ownKey = "keymaps"

    /// What the choice is stored as: "idea", "vscode", "sublime" — or, for a set of the user's own, its name.
    private(set) var id: String
    private(set) var name: String
    /// The built-in set this one began from, and goes back to with Restore Defaults.
    let base: String
    private(set) var isOwn = false
    /// With ← and →, the previous and the next tab: ⌃ in IDEA, ⌥⌘ in the other two.
    let tabArrows: NSEvent.ModifierFlags
    private let preset: [Command: Shortcut]
    private var byCommand: [Command: Shortcut]
    private var byShortcut = [Shortcut: Command]()
    /// The other shortcuts the editor this set is taken from gives a command besides its first. They are not shown
    /// or edited in the settings; one the user has bound to something else gives way.
    let second: [Command: [Shortcut]]
    private let bySecond: [Shortcut: Command]

    init(name: String, id: String? = nil, _ bindings: [Command: String], second: [Command: [String]] = [:], tabArrows: NSEvent.ModifierFlags = .control) {
        self.name = name
        self.id = id ?? name
        base = id ?? name
        self.tabArrows = tabArrows
        var forward = [Command: Shortcut]()
        for (command, spec) in bindings {
            assert(Shortcut(spec) != nil, spec)
            forward[command] = Shortcut(spec)
        }
        preset = forward
        byCommand = forward
        self.second = second.mapValues { $0.compactMap(Shortcut.init) }
        var also = [Shortcut: Command]()
        for (command, shortcuts) in self.second { for s in shortcuts { also[s] = command } }
        bySecond = also
        reindex()
    }

    private mutating func reindex() {
        byShortcut = Dictionary(byCommand.map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
    }

    subscript(command: Command) -> Shortcut? { byCommand[command] }
    func command(for event: NSEvent) -> Command? { Shortcut(event: event).flatMap { command(for: $0) } }
    func command(for shortcut: Shortcut) -> Command? { byShortcut[shortcut] ?? bySecond[shortcut] }
    /// The command's shortcuts that are not its first and that nothing else has taken.
    func others(for command: Command) -> [Shortcut] { (second[command] ?? []).filter { byShortcut[$0] == nil } }

    /// Binds (or, with nil, unbinds) a command; a shortcut another command had is taken from it.
    mutating func set(_ shortcut: Shortcut?, for command: Command) {
        bind(shortcut, to: command)
        save()
    }

    mutating func bind(_ shortcut: Shortcut?, to command: Command) {
        if let shortcut, let other = byShortcut[shortcut], other != command { byCommand[other] = nil }
        byCommand[command] = shortcut
        reindex()
    }

    mutating func resetToDefaults() {
        byCommand = preset
        reindex()
        save()
    }

    /// A set of the user's own: the keys as they are here now, under another name.
    func copy(named name: String) -> Keymap {
        var map = self
        map.id = name
        map.name = name
        map.isOwn = true
        return map
    }

    /// What differs from the built-in set.
    var changes: [String: String] {
        var changes = [String: String]()
        for command in Command.allCases where byCommand[command] != preset[command] {
            changes[command.rawValue] = byCommand[command]?.spec ?? ""
        }
        return changes
    }

    func applying(_ changes: [String: String]) -> Keymap {
        var map = self
        for (raw, spec) in changes {
            guard let command = Command(rawValue: raw) else { continue }
            map.byCommand[command] = Shortcut(spec)
        }
        map.reindex()
        return map
    }

    // MARK: In defaults

    /// IDEA's changes lie where they lay before there was a choice of sets.
    private static func changesKey(_ id: String) -> String { id == idea.id ? "keymap" : "keymap." + id }
    private static var own: [String: Any] { UserDefaults.standard.dictionary(forKey: ownKey) ?? [:] }
    static var ownNames: [String] { own.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
    static func builtIn(_ id: String) -> Keymap { builtIn.first { $0.id == id } ?? idea }

    private func save() {
        let defaults = UserDefaults.standard
        if isOwn {
            var own = Keymap.own
            own[id] = ["base": base, "changes": changes]
            defaults.set(own, forKey: Keymap.ownKey)
        } else {
            defaults.set(changes, forKey: Keymap.changesKey(id))
        }
        NotificationCenter.default.post(name: Keymap.changed, object: nil)
    }

    private static func stored(_ id: String) -> Keymap {
        if let mine = own[id] as? [String: Any] {
            return builtIn(mine["base"] as? String ?? "").copy(named: id).applying(mine["changes"] as? [String: String] ?? [:])
        }
        let map = builtIn(id)
        return map.applying(UserDefaults.standard.dictionary(forKey: changesKey(map.id)) as? [String: String] ?? [:])
    }

    @MainActor static var current = stored(UserDefaults.standard.string(forKey: chosenKey) ?? idea.id)

    @MainActor static func choose(_ id: String) {
        current = stored(id)
        UserDefaults.standard.set(current.id, forKey: chosenKey)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// The name as it can be given to a new set: trimmed, and not one a set already has. Nil — there is nothing to call it.
    static func free(_ wanted: String, taken: [String]) -> String? {
        let name = wanted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        let taken = Set((taken + builtIn.flatMap { [$0.id, $0.name] }).map { $0.lowercased() })
        var free = name, n = 2
        while taken.contains(free.lowercased()) { free = "\(name) \(n)"; n += 1 }
        return free
    }

    /// The current set, copied under a name of the user's, becomes the current one.
    @MainActor @discardableResult static func duplicate(as wanted: String) -> Bool {
        guard let name = free(wanted, taken: ownNames) else { return false }
        current = current.copy(named: name)
        UserDefaults.standard.set(name, forKey: chosenKey)
        current.save()
        return true
    }

    /// A set of the user's own goes; the built-in one it began from is the current one again.
    @MainActor static func removeCurrent() {
        guard current.isOwn else { return }
        var own = Keymap.own
        own[current.id] = nil
        UserDefaults.standard.set(own, forKey: ownKey)
        choose(current.base)
    }

    // MARK: The built-in sets

    static let builtIn = [idea, vscode, sublime]

    private static let common: [Command: String] = [
        .newFile: "cmd+n", .openFile: "cmd+o", .save: "cmd+s", .saveAs: "cmd+shift+s", .closeWindow: "cmd+w",
        .undo: "cmd+z", .redo: "cmd+shift+z", .cut: "cmd+x", .copy: "cmd+c", .paste: "cmd+v", .selectAll: "cmd+a",
        .toggleComment: "cmd+/", .find: "cmd+f", .findNext: "cmd+g", .findPrevious: "cmd+shift+g", .findInFiles: "cmd+shift+f",
        .matchCase: "cmd+alt+c", .words: "cmd+alt+w",
    ]

    /// IntelliJ IDEA's default macOS keymap, for the commands Modest has.
    static let idea = Keymap(name: "IntelliJ IDEA (macOS)", id: "idea", common.merging([
        .revert: "cmd+alt+y",
        .addNextOccurrence: "ctrl+g", .unselectOccurrence: "ctrl+shift+g", .selectAllOccurrences: "ctrl+cmd+g",
        .duplicateLine: "cmd+d", .deleteLine: "cmd+backspace",
        .moveLineUp: "alt+shift+up", .moveLineDown: "alt+shift+down", .moveStatementUp: "cmd+shift+up", .moveStatementDown: "cmd+shift+down",
        .startNewLine: "shift+return", .startNewLineBefore: "cmd+alt+return", .joinLines: "ctrl+shift+j",
        .toggleBlockComment: "cmd+alt+/", .toggleCase: "cmd+shift+u", .reformat: "cmd+alt+l",
        .extendSelection: "alt+up", .shrinkSelection: "alt+down",
        .run: "ctrl+shift+r",
        .replace: "cmd+r", .goToFile: "cmd+shift+o", .regex: "cmd+alt+x",
        .goToLine: "cmd+l", .fileStructure: "cmd+f12", .goToDeclaration: "cmd+b", .back: "cmd+[", .forward: "cmd+]", .lastEditLocation: "cmd+shift+backspace",
        .matchingBrace: "ctrl+m", .blockStart: "cmd+alt+[", .blockEnd: "cmd+alt+]",
        .nextChange: "ctrl+alt+shift+down", .previousChange: "ctrl+alt+shift+up",
        .nextError: "f2", .previousError: "shift+f2",
        .toggleSidebar: "cmd+1", .zoomIn: "ctrl+shift+.", .zoomOut: "ctrl+shift+,", .zoomReset: "cmd+0",
        // IDEA folds with ⌘− / ⌘+ (which is ⌘= on the keyboard); the font size, which had those, has IDEA's keys now.
        .foldCollapse: "cmd+-", .foldExpand: "cmd+=", .foldCollapseAll: "cmd+shift+-", .foldExpandAll: "cmd+shift+=",
    ]) { _, own in own }, second: [
        .back: ["cmd+alt+left"], .forward: ["cmd+alt+right"],
        .toggleBlockComment: ["cmd+shift+/", "ctrl+shift+/"],
        .redo: ["alt+shift+backspace"], .cut: ["shift+delete"],
    ])

    /// Visual Studio Code's default macOS keybindings. What it does in two presses (⌘K ⌘0 folds all, ⌘K R reveals
    /// in Finder) has no key here: a shortcut is one press.
    static let vscode = Keymap(name: "Visual Studio Code (macOS)", id: "vscode", common.merging([
        .addNextOccurrence: "cmd+d", .unselectOccurrence: "cmd+u", .selectAllOccurrences: "cmd+shift+l",   // ⌘U is its Cursor Undo
        .duplicateLine: "alt+shift+down", .deleteLine: "cmd+shift+k", .moveLineUp: "alt+up", .moveLineDown: "alt+down",
        .startNewLine: "cmd+return", .startNewLineBefore: "cmd+shift+return", .joinLines: "ctrl+j",
        .toggleBlockComment: "alt+shift+a", .reformat: "alt+shift+f",
        .extendSelection: "ctrl+shift+cmd+right", .shrinkSelection: "ctrl+shift+cmd+left",
        .run: "ctrl+f5",
        .replace: "cmd+alt+f", .goToFile: "cmd+p", .regex: "cmd+alt+r",
        .goToLine: "ctrl+g", .fileStructure: "cmd+shift+o", .goToDeclaration: "f12", .back: "ctrl+-", .forward: "ctrl+shift+-",
        .matchingBrace: "cmd+shift+\\",
        .nextChange: "alt+f5", .previousChange: "alt+shift+f5", .nextError: "f8", .previousError: "shift+f8",
        .toggleSidebar: "cmd+b", .toggleWrap: "alt+z", .toggleRenderMarkdown: "cmd+shift+v",
        .zoomIn: "cmd+=", .zoomOut: "cmd+-",
        .foldCollapse: "cmd+alt+[", .foldExpand: "cmd+alt+]",
        .tab1: "ctrl+1", .tab2: "ctrl+2", .tab3: "ctrl+3", .tab4: "ctrl+4", .tab5: "ctrl+5", .tab6: "ctrl+6", .tab7: "ctrl+7", .tab8: "ctrl+8", .tab9: "ctrl+9",
        .lastTab: "ctrl+0",
    ]) { _, own in own }, second: [
        .findNext: ["f3"], .findPrevious: ["shift+f3"], .selectAllOccurrences: ["cmd+f2"],
    ], tabArrows: [.command, .option])

    /// Sublime Text's default macOS keybindings, less its two-press ones (⌘K ⌘B, the sidebar; ⌘K ⌘U, upper case).
    static let sublime = Keymap(name: "Sublime Text (macOS)", id: "sublime", common.merging([
        .addNextOccurrence: "cmd+d", .unselectOccurrence: "cmd+u", .selectAllOccurrences: "ctrl+cmd+g",   // ⌘U is its Soft Undo
        .duplicateLine: "cmd+shift+d", .deleteLine: "ctrl+shift+k", .moveLineUp: "ctrl+cmd+up", .moveLineDown: "ctrl+cmd+down",
        .startNewLine: "cmd+return", .startNewLineBefore: "cmd+shift+return", .joinLines: "cmd+j",
        .toggleBlockComment: "cmd+alt+/",
        .extendSelection: "cmd+shift+space",   // its Expand Selection to Scope
        .run: "cmd+b",                         // its Build
        .replace: "cmd+alt+f", .goToFile: "cmd+p", .regex: "cmd+alt+r",
        .goToLine: "ctrl+g", .fileStructure: "cmd+r", .goToDeclaration: "f12", .back: "ctrl+-", .forward: "ctrl+shift+-",
        .matchingBrace: "ctrl+m",
        .nextChange: "ctrl+.", .previousChange: "ctrl+,", .nextError: "f4", .previousError: "shift+f4",
        .zoomIn: "cmd+=", .zoomOut: "cmd+-",
        .foldCollapse: "cmd+alt+[", .foldExpand: "cmd+alt+]",
        .tab1: "cmd+1", .tab2: "cmd+2", .tab3: "cmd+3", .tab4: "cmd+4", .tab5: "cmd+5", .tab6: "cmd+6", .tab7: "cmd+7", .tab8: "cmd+8", .tab9: "cmd+9",
    ]) { _, own in own }, second: [
        .redo: ["cmd+y"], .goToDeclaration: ["cmd+alt+down"],
    ], tabArrows: [.command, .option])
}
