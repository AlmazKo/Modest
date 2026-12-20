import XCTest
@testable import Modest

/// The default shortcuts are IntelliJ IDEA's for macOS: the ones a hand already knows must not drift.
final class KeymapTests: XCTestCase {
    private let idea = Keymap.idea

    func testTheDefaultsAreIdeasMacShortcuts() {
        let expected: [(Command, String)] = [
            (.save, "cmd+s"), (.closeWindow, "cmd+w"), (.undo, "cmd+z"), (.redo, "cmd+shift+z"),
            (.duplicateLine, "cmd+d"), (.deleteLine, "cmd+backspace"),
            (.moveLineUp, "alt+shift+up"), (.moveLineDown, "alt+shift+down"),
            (.moveStatementUp, "cmd+shift+up"), (.moveStatementDown, "cmd+shift+down"),
            (.startNewLine, "shift+return"), (.joinLines, "ctrl+shift+j"),
            (.toggleComment, "cmd+/"), (.toggleBlockComment, "cmd+alt+/"), (.reformat, "cmd+alt+l"),
            (.extendSelection, "alt+up"), (.shrinkSelection, "alt+down"),
            (.addNextOccurrence, "ctrl+g"), (.selectAllOccurrences, "ctrl+cmd+g"),
            (.find, "cmd+f"), (.replace, "cmd+r"), (.findInFiles, "cmd+shift+f"), (.goToFile, "cmd+shift+o"),
            (.goToLine, "cmd+l"), (.goToDeclaration, "cmd+b"), (.fileStructure, "cmd+f12"),
            (.back, "cmd+["), (.forward, "cmd+]"), (.lastEditLocation, "cmd+shift+backspace"),
            (.nextError, "f2"), (.previousError, "shift+f2"),
            (.foldCollapse, "cmd+-"), (.foldExpand, "cmd+="), (.foldCollapseAll, "cmd+shift+-"), (.foldExpandAll, "cmd+shift+="),
            (.toggleSidebar, "cmd+1"), (.run, "ctrl+shift+r"),
        ]
        for (command, keys) in expected {
            XCTAssertEqual(idea[command], Shortcut(keys), command.rawValue)
        }
    }

    func testNoTwoCommandsShareAShortcut() {
        // The keys the menu holds outside the keymap: Settings, Hide, Hide Others, Quit, Minimize, the tabs.
        let fixed = ["cmd+,", "cmd+h", "cmd+alt+h", "cmd+q", "cmd+m", "ctrl+tab", "ctrl+shift+tab", "cmd+shift+]", "cmd+shift+["].compactMap(Shortcut.init)
        for keymap in Keymap.builtIn {
            var owners = [Shortcut: Command]()
            for command in Command.allCases {
                guard let shortcut = keymap[command] else { continue }
                XCTAssertNil(owners[shortcut], "\(keymap.name): \(command.rawValue) and \(owners[shortcut]?.rawValue ?? "") share a shortcut")
                owners[shortcut] = command
            }
            XCTAssertGreaterThan(owners.count, 50, keymap.name)
            for (command, shortcuts) in keymap.second {
                for s in shortcuts { XCTAssertNil(owners[s], "\(keymap.name): \(command.rawValue)'s other shortcut is \(owners[s]?.rawValue ?? "")'s first") }
            }
            let arrows = ["left", "right"].compactMap(Shortcut.init).map { Shortcut.display(key: $0.key, modifiers: keymap.tabArrows) }
            for (shortcut, command) in owners {
                XCTAssertFalse(fixed.contains(shortcut), "\(keymap.name): \(command.rawValue) has a key of the menu's own")
                XCTAssertFalse(arrows.contains(shortcut.display), "\(keymap.name): \(command.rawValue) has the tabs' arrows")
            }
        }
    }

    func testEveryShortcutLeadsBackToItsCommand() {
        for keymap in Keymap.builtIn {
            for command in Command.allCases {
                guard let shortcut = keymap[command] else { continue }
                XCTAssertEqual(keymap.command(for: shortcut), command, "\(keymap.name): \(command.rawValue)")
            }
        }
    }

    func testVisualStudioCodesMacShortcuts() {
        let expected: [(Command, String)] = [
            (.save, "cmd+s"), (.goToFile, "cmd+p"), (.findInFiles, "cmd+shift+f"), (.replace, "cmd+alt+f"), (.goToLine, "ctrl+g"),
            (.fileStructure, "cmd+shift+o"), (.goToDeclaration, "f12"), (.back, "ctrl+-"), (.forward, "ctrl+shift+-"),
            (.addNextOccurrence, "cmd+d"), (.selectAllOccurrences, "cmd+shift+l"),
            (.duplicateLine, "alt+shift+down"), (.deleteLine, "cmd+shift+k"), (.moveLineUp, "alt+up"), (.moveLineDown, "alt+down"),
            (.startNewLine, "cmd+return"), (.startNewLineBefore, "cmd+shift+return"), (.joinLines, "ctrl+j"),
            (.toggleComment, "cmd+/"), (.toggleBlockComment, "alt+shift+a"), (.reformat, "alt+shift+f"),
            (.extendSelection, "ctrl+shift+cmd+right"), (.shrinkSelection, "ctrl+shift+cmd+left"),
            (.matchingBrace, "cmd+shift+\\"), (.nextError, "f8"), (.previousError, "shift+f8"),
            (.toggleSidebar, "cmd+b"), (.toggleWrap, "alt+z"), (.zoomIn, "cmd+="), (.zoomOut, "cmd+-"),
            (.foldCollapse, "cmd+alt+["), (.foldExpand, "cmd+alt+]"), (.tab1, "ctrl+1"), (.lastTab, "ctrl+0"),
        ]
        for (command, keys) in expected { XCTAssertEqual(Keymap.vscode[command], Shortcut(keys), command.rawValue) }
        XCTAssertEqual(Keymap.vscode.command(for: Shortcut("f3")!), .findNext)
        // Its two-press shortcuts have no key here.
        for command in [Command.foldCollapseAll, .foldExpandAll, .revealInFinder, .lastEditLocation] { XCTAssertNil(Keymap.vscode[command], command.rawValue) }
    }

    func testSublimeTextsMacShortcuts() {
        let expected: [(Command, String)] = [
            (.goToFile, "cmd+p"), (.fileStructure, "cmd+r"), (.goToLine, "ctrl+g"), (.goToDeclaration, "f12"), (.findInFiles, "cmd+shift+f"),
            (.replace, "cmd+alt+f"), (.addNextOccurrence, "cmd+d"), (.selectAllOccurrences, "ctrl+cmd+g"),
            (.duplicateLine, "cmd+shift+d"), (.deleteLine, "ctrl+shift+k"), (.moveLineUp, "ctrl+cmd+up"), (.moveLineDown, "ctrl+cmd+down"),
            (.startNewLine, "cmd+return"), (.joinLines, "cmd+j"), (.toggleBlockComment, "cmd+alt+/"), (.extendSelection, "cmd+shift+space"),
            (.matchingBrace, "ctrl+m"), (.back, "ctrl+-"), (.forward, "ctrl+shift+-"), (.nextError, "f4"), (.run, "cmd+b"),
            (.foldCollapse, "cmd+alt+["), (.foldExpand, "cmd+alt+]"), (.tab1, "cmd+1"), (.tab9, "cmd+9"),
        ]
        for (command, keys) in expected { XCTAssertEqual(Keymap.sublime[command], Shortcut(keys), command.rawValue) }
        XCTAssertEqual(Keymap.sublime.command(for: Shortcut("cmd+y")!), .redo)
        for command in [Command.toggleSidebar, .toggleCase, .foldCollapseAll] { XCTAssertNil(Keymap.sublime[command], command.rawValue) }
    }

    func testAKeymapOfOnesOwnBeginsAsACopyAndGoesBackToItsBuiltInOne() {
        var changed = Keymap.vscode
        changed.bind(Shortcut("cmd+shift+y"), to: .save)
        let mine = changed.copy(named: "Mine")
        XCTAssertTrue(mine.isOwn)
        XCTAssertFalse(Keymap.vscode.isOwn)
        XCTAssertEqual(mine.name, "Mine")
        XCTAssertEqual(mine.base, "vscode")
        XCTAssertEqual(mine[.save], Shortcut("cmd+shift+y"))
        XCTAssertEqual(mine[.goToFile], Shortcut("cmd+p"))
        XCTAssertEqual(mine.changes, ["save": "shift+cmd+y"])
        // As it is read back from defaults: the built-in set, the name, the changes.
        let read = Keymap.builtIn(mine.base).copy(named: "Mine").applying(mine.changes)
        XCTAssertEqual(read[.save], mine[.save])
        XCTAssertEqual(read.changes, mine.changes)
    }

    func testANewKeymapsNameIsNotOneAnotherHas() {
        XCTAssertNil(Keymap.free("  ", taken: []))
        XCTAssertEqual(Keymap.free(" Mine ", taken: []), "Mine")
        XCTAssertEqual(Keymap.free("mine", taken: ["Mine", "mine 2"]), "mine 3")
        XCTAssertEqual(Keymap.free("vscode", taken: []), "vscode 2")
        XCTAssertEqual(Keymap.free("Sublime Text (macOS)", taken: []), "Sublime Text (macOS) 2")
    }

    func testFunctionKeysAreWrittenAndShownByName() {
        XCTAssertEqual(Shortcut("alt+f5")?.spec, "alt+f5")
        XCTAssertEqual(Shortcut("ctrl+f5")?.display, "⌃F5")
        XCTAssertEqual(Shortcut("shift+f12")?.display, "⇧F12")
        XCTAssertEqual(Shortcut("cmd+-")?.display, "⌘−")
        XCTAssertEqual(Shortcut("cmd+-")?.spec, "cmd+-")
    }

    func testSelectingATabByNumberHasNoShortcutAsInIdea() {
        for command in [Command.tab1, .tab5, .tab9, .lastTab] { XCTAssertNil(idea[command], command.rawValue) }
    }

    func testAShortcutWithoutCommandOrControlIsLeftToTheEditorNotTheMenu() {
        XCTAssertEqual(Shortcut("shift+return")?.worksFromMenu, false)
        XCTAssertEqual(Shortcut("alt+up")?.worksFromMenu, false)
        XCTAssertEqual(Shortcut("f2")?.worksFromMenu, false)
        XCTAssertEqual(Shortcut("alt+shift+down")?.worksFromMenu, false)
        XCTAssertEqual(Shortcut("cmd+d")?.worksFromMenu, true)
        XCTAssertEqual(Shortcut("ctrl+g")?.worksFromMenu, true)
    }

    func testAShortcutIsTheSameHoweverItsModifiersAreOrdered() {
        XCTAssertEqual(Shortcut("cmd+shift+z"), Shortcut("shift+cmd+z"))
        XCTAssertNotEqual(Shortcut("cmd+z"), Shortcut("cmd+shift+z"))
        XCTAssertNil(Shortcut(""))
    }
}
