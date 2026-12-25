import XCTest
@testable import Modest

@MainActor
final class SettingsWindowTests: XCTestCase {
    func testNumberFieldCommitsOnFocusLossAndCancelsWithEscape() throws {
        var value = 12.0
        let field = SettingNumberField(Settings.fontSizes, read: { value }, write: { value = $0 })
        let window = NSWindow(contentRect: field.frame, styleMask: .titled, backing: .buffered, defer: false)
        window.contentView?.addSubview(field)
        func edit(_ text: String) throws -> NSTextView {
            XCTAssertTrue(window.makeFirstResponder(field))
            let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
            editor.string = text
            editor.didChangeText()
            return editor
        }

        _ = try edit("31,5")
        field.refresh()
        XCTAssertEqual(value, 12)
        XCTAssertEqual(field.currentEditor()?.string, "31,5")
        XCTAssertTrue(window.makeFirstResponder(nil))
        XCTAssertEqual(value, 31.5)
        let editor = try edit("16")
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(value, 31.5)
        XCTAssertEqual(field.stringValue, value.formatted(.number.grouping(.never)))
        let next = try edit("8")
        next.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(value, 8)
    }

    func testNumberFieldValidation() {
        var value = 1.1
        let field = SettingNumberField(Settings.lineSpacings, kind: .lineSpacing, read: { value }, write: { value = $0 })
        func commit(_ input: String, to field: SettingNumberField) {
            field.stringValue = input
            field.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification))
        }
        commit(" 1.25 ", to: field)
        XCTAssertEqual(value, 1.25)
        for text in ["", "0", "3.1", "1.2.3", "2px", "nan", "1e0"] {
            commit(text, to: field)
            XCTAssertEqual(value, 1.25)
            XCTAssertEqual(field.stringValue, value.formatted(.number.grouping(.never)))
        }
        value = 13
        let size = SettingNumberField(Settings.treeSizes, read: { value }, write: { value = $0 })
        commit("13.5", to: size)
        XCTAssertEqual(value, 13.5)
        commit("13,7", to: size)
        XCTAssertEqual(value, 13.7)
        for text in ["13.45", "14,01", "15.00", "15,1.2"] {
            XCTAssertFalse(size.formatter!.isPartialStringValid(text, newEditingString: nil, errorDescription: nil))
            commit(text, to: size)
            XCTAssertEqual(value, 13.7)
        }
        commit("18", to: size)
        XCTAssertEqual(value, 18)
    }

    func testArrowKeysApplyImmediatelyAndStayInRange() throws {
        func check(_ range: ClosedRange<Int>, _ kind: SettingNumberField.Kind, from start: Double, to next: Double) throws {
            var value = start
            let field = SettingNumberField(range, kind: kind, read: { value }, write: { value = $0 })
            let window = NSWindow(contentRect: field.frame, styleMask: .titled, backing: .buffered, defer: false)
            window.contentView?.addSubview(field)
            XCTAssertTrue(window.makeFirstResponder(field))
            let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
            func arrow(_ up: Bool) throws {
                let key = up ? "\u{F700}" : "\u{F701}"
                let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad],
                                                          timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                          characters: key, charactersIgnoringModifiers: key, isARepeat: false,
                                                          keyCode: up ? 126 : 125))
                editor.interpretKeyEvents([event])
                XCTAssertTrue(field.currentEditor() === editor)
            }
            try arrow(true)
            XCTAssertEqual(value, next, accuracy: 0.00001)
            XCTAssertEqual(editor.string, next.formatted(.number.grouping(.never)))
            try arrow(false)
            XCTAssertEqual(value, start, accuracy: 0.00001)
            editor.string = String(range.lowerBound)
            try arrow(false)
            XCTAssertEqual(value, Double(range.lowerBound))
            editor.string = String(range.upperBound)
            try arrow(true)
            XCTAssertEqual(value, Double(range.upperBound))
            XCTAssertTrue(window.makeFirstResponder(nil))
            XCTAssertEqual(value, Double(range.upperBound))
        }

        try check(Settings.fontSizes, .fontSize, from: 13, to: 13.5)
        try check(Settings.treeSizes, .fontSize, from: 8, to: 8.5)
        try check(Settings.pageSizes, .fontSize, from: 15, to: 15.5)
        try check(Settings.treeSpacings, .rowSpacing, from: 2, to: 3)
        try check(Settings.lineSpacings, .lineSpacing, from: 1.1, to: 1.2)
    }

    func testGeneralEditorAndKeymapHaveSeparateControls() throws {
        let controller = SettingsWindowController.shared
        let window = try XCTUnwrap(controller.window)
        let content = try XCTUnwrap(window.contentView)
        defer { controller.selectRow(0) }

        func labels(_ view: NSView) -> Set<String> {
            if view.isHidden { return [] }
            if let label = view as? NSTextField { return [label.stringValue] }
            return view.subviews.reduce(into: Set<String>()) { $0.formUnion(labels($1)) }
        }

        let general: Set<String> = ["Appearance", "Theme", "Markdown Text Size", "Sidebar File Tree", "File Tabs", "Terminal"]
        let editor: Set<String> = ["Font", "Caret", "Show Invisibles", "Syntax Check", "Autosave", "Fold by Default"]
        XCTAssertEqual(window.title, "General")
        XCTAssertTrue(general.isSubset(of: labels(content)))
        XCTAssertTrue(editor.isDisjoint(with: labels(content)))

        controller.selectRow(1)
        XCTAssertEqual(window.title, "Editor")
        XCTAssertTrue(editor.isSubset(of: labels(content)))
        XCTAssertTrue(general.isDisjoint(with: labels(content)))

        controller.selectRow(2)
        XCTAssertEqual(window.title, "Keymap")
        XCTAssertFalse(labels(content).contains("Fold by Default"))

        controller.selectRow(0)
        XCTAssertEqual(window.title, "General")
        XCTAssertTrue(general.isSubset(of: labels(content)))
    }
}
