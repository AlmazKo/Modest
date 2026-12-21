import AppKit

/// Keep dynamic submenus alive when keyboard shortcuts change and the menu bar is rebuilt.
@MainActor struct MainMenu {
    let recentMenu = NSMenu(title: String(localized: .menuOpenRecent))
    /// As IDEA's encoding switch offers: read the file again in another encoding, or write it in another one.
    let reopenMenu = NSMenu(title: String(localized: .menuReopenWithEncoding))
    let convertMenu = NSMenu(title: String(localized: .menuConvertToEncoding))

    func build(delegate: NSMenuDelegate, keymap: Keymap) -> (main: NSMenu, windows: NSMenu) {
        let main = NSMenu()
        func menu(_ title: String, _ build: (NSMenu) -> Void) -> NSMenu {
            let m = NSMenu(title: title)
            build(m)
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = m
            main.addItem(item)
            return m
        }
        func sub(_ parent: NSMenu, _ m: NSMenu) {
            // The previous menu bar is still installed while its replacement is built.
            m.supermenu?.items.first { $0.submenu === m }?.submenu = nil
            m.delegate = delegate
            parent.addItem(withTitle: m.title, action: nil, keyEquivalent: "").submenu = m
        }
        @discardableResult
        func add(_ m: NSMenu, _ title: String, _ action: Selector, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = m.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = mods
            return item
        }
        /// IDEA's other shortcut for a command: an item nobody sees, there for its key alone.
        func also(_ m: NSMenu, _ title: String, _ action: Selector, _ key: String, _ mods: NSEvent.ModifierFlags) {
            let item = add(m, title, action, key, mods)
            item.isHidden = true
            item.allowsKeyEquivalentWhenHidden = true
        }
        func command(_ m: NSMenu, _ commands: Command...) {
            for c in commands {
                let item = m.addItem(withTitle: c.title, action: c.selector, keyEquivalent: "")
                if let s = keymap[c], s.worksFromMenu {
                    item.keyEquivalent = s.key
                    item.keyEquivalentModifierMask = s.modifiers
                }
                for s in keymap.others(for: c) where s.worksFromMenu { also(m, c.title, c.selector, s.key, s.modifiers) }
            }
        }

        _ = menu("Modest") { m in
            add(m, String(localized: .menuAboutModest), #selector(AppDelegate.showAbout(_:)))
            add(m, String(localized: .menuSettings), #selector(AppDelegate.showSettings(_:)), ",")
            m.addItem(.separator())
            add(m, String(localized: .menuHideModest), #selector(NSApplication.hide(_:)), "h")
            add(m, String(localized: .menuHideOthers), #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
            m.addItem(.separator())
            add(m, String(localized: .menuQuitModest), #selector(NSApplication.terminate(_:)), "q")
        }
        _ = menu(String(localized: .menuFile)) { m in
            command(m, .newFile, .openFile)
            sub(m, recentMenu)
            m.addItem(.separator())
            command(m, .save, .saveAs, .revert)
            sub(m, reopenMenu)
            sub(m, convertMenu)
            m.addItem(.separator())
            command(m, .revealInFinder)
            m.addItem(.separator())
            command(m, .run)
            m.addItem(.separator())
            command(m, .closeWindow)
        }
        _ = menu(String(localized: .menuEdit)) { m in
            command(m, .undo, .redo)
            m.addItem(.separator())
            command(m, .cut, .copy, .paste, .selectAll)
            m.addItem(.separator())
            command(m, .addNextOccurrence, .unselectOccurrence, .selectAllOccurrences)
            m.addItem(.separator())
            command(m, .duplicateLine, .deleteLine, .moveLineUp, .moveLineDown, .moveStatementUp, .moveStatementDown, .startNewLine, .startNewLineBefore, .joinLines)
            m.addItem(.separator())
            command(m, .toggleComment, .toggleBlockComment, .toggleCase, .reformat, .extendSelection, .shrinkSelection)
            m.addItem(.separator())
            let find = NSMenu(title: String(localized: .menuFind))
            command(find, .find, .replace, .findNext, .findPrevious)
            find.addItem(.separator())
            command(find, .findInFiles)
            find.addItem(.separator())
            command(find, .matchCase, .words, .regex)
            m.addItem(withTitle: find.title, action: nil, keyEquivalent: "").submenu = find
        }
        _ = menu(String(localized: .menuNavigate)) { m in
            command(m, .goToFile, .goToLine, .fileStructure, .goToDeclaration)
            m.addItem(.separator())
            command(m, .back, .forward, .lastEditLocation)
            m.addItem(.separator())
            command(m, .matchingBrace, .blockStart, .blockEnd)
            m.addItem(.separator())
            command(m, .nextChange, .previousChange, .nextConflict, .previousConflict)
            command(m, .nextError, .previousError)
        }
        _ = menu(String(localized: .menuView)) { m in
            m.delegate = delegate
            command(m, .toggleSidebar)
            m.addItem(.separator())
            command(m, .toggleWrap, .toggleLineNumbers, .toggleInvisibles, .toggleMinimap, .toggleStatusBar, .toggleSyntaxErrors, .toggleRenderMarkdown)
            let options = m.addItem(withTitle: String(localized: .htmlOptions), action: nil, keyEquivalent: "")
            options.identifier = NSUserInterfaceItemIdentifier("htmlOptions")
            options.isHidden = true
            command(m, .toggleSideBySide)
            m.addItem(.separator())
            command(m, .zoomIn, .zoomOut, .zoomReset)
            m.addItem(.separator())
            command(m, .foldCollapse, .foldExpand, .foldCollapseAll, .foldExpandAll)
        }
        let windows = menu(String(localized: .menuWindow)) { m in
            add(m, String(localized: .menuMinimize), #selector(NSWindow.performMiniaturize(_:)), "m")
            add(m, String(localized: .menuZoom), #selector(NSWindow.performZoom(_:)))
            m.addItem(.separator())
            add(m, String(localized: .menuSelectNextTab), #selector(AppDelegate.nextTab(_:)), "\t", .control)
            add(m, String(localized: .menuSelectPreviousTab), #selector(AppDelegate.previousTab(_:)), "\t", [.control, .shift])
            // Select Next / Previous Tab as IDEA, VS Code and Sublime all have it, and with the arrows as the keymap's editor has.
            let left = String(UnicodeScalar(NSLeftArrowFunctionKey)!), right = String(UnicodeScalar(NSRightArrowFunctionKey)!)
            also(m, String(localized: .menuShowNextTab), #selector(AppDelegate.nextTab(_:)), "}", .command)   // ⇧⌘], written as the keyboard types it
            also(m, String(localized: .menuShowNextTab), #selector(AppDelegate.nextTab(_:)), right, keymap.tabArrows)
            also(m, String(localized: .menuShowPreviousTab), #selector(AppDelegate.previousTab(_:)), "{", .command)
            also(m, String(localized: .menuShowPreviousTab), #selector(AppDelegate.previousTab(_:)), left, keymap.tabArrows)
            // By number, as IDEA has them: no shortcut until one is given in the settings.
            let numbered = NSMenu(title: String(localized: .menuSelectTab))
            command(numbered, .tab1, .tab2, .tab3, .tab4, .tab5, .tab6, .tab7, .tab8, .tab9, .lastTab)
            m.addItem(withTitle: String(localized: .menuSelectTab), action: nil, keyEquivalent: "").submenu = numbered
        }
        return (main, windows)
    }
}
