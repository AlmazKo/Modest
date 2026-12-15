import XCTest
@testable import Modest

@MainActor
final class MainMenuTests: XCTestCase {
    private final class Delegate: NSObject, NSMenuDelegate {}

    private func items(in menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { item in [item] + (item.submenu.map { items(in: $0) } ?? []) }
    }

    func testRebuildUsesNewShortcutsAndKeepsDynamicMenus() throws {
        let delegate = Delegate()
        let menus = MainMenu()
        let first = menus.build(delegate: delegate, keymap: .idea)
        let save = try XCTUnwrap(items(in: first.main).first { $0.action == Command.save.selector })
        XCTAssertEqual(save.keyEquivalent, "s")
        let custom = Keymap(name: "Test", [.save: "cmd+shift+k"])
        let second = menus.build(delegate: delegate, keymap: custom)
        let all = items(in: second.main)
        let rebound = try XCTUnwrap(all.first { $0.action == Command.save.selector })
        XCTAssertEqual(rebound.keyEquivalent, "k")
        XCTAssertEqual(rebound.keyEquivalentModifierMask, [.command, .shift])
        XCTAssertTrue(all.contains { $0.submenu === second.windows })
        for menu in [menus.recentMenu, menus.reopenMenu, menus.convertMenu] {
            XCTAssertTrue(menu.delegate === delegate)
            XCTAssertEqual(all.filter { $0.submenu === menu }.count, 1)
        }
    }

    func testSecondaryShortcutOnlyAppearsWhenUnclaimed() {
        let delegate = Delegate()
        let menus = MainMenu()
        let normal = menus.build(delegate: delegate, keymap: .idea)
        let back = items(in: normal.main).filter { $0.action == Command.back.selector && $0.isHidden }
        XCTAssertEqual(back.count, 1)
        XCTAssertTrue(back.first?.allowsKeyEquivalentWhenHidden == true)
        var custom = Keymap.idea
        custom.bind(Shortcut("cmd+alt+left"), to: .save)
        let rebound = menus.build(delegate: delegate, keymap: custom)
        XCTAssertFalse(items(in: rebound.main).contains { $0.action == Command.back.selector && $0.isHidden })
    }

    func testTheArrowsThatChangeTabsAreTheKeymapsOwn() {
        let delegate = Delegate()
        let right = String(UnicodeScalar(NSRightArrowFunctionKey)!)
        for (keymap, modifiers) in [(Keymap.idea, NSEvent.ModifierFlags.control), (.vscode, [.command, .option]), (.sublime, [.command, .option])] {
            let bar = MainMenu().build(delegate: delegate, keymap: keymap)
            let next = items(in: bar.main).filter { $0.action == #selector(AppDelegate.nextTab(_:)) && $0.keyEquivalent == right }
            XCTAssertEqual(next.map(\.keyEquivalentModifierMask), [modifiers], keymap.name)
        }
    }
}
