import XCTest
@testable import Modest

/// A file that must not be changed — read inexactly, not writable, or only partly loaded — stays as it is
/// whatever command reaches the editor or the table over it.
@MainActor
final class ReadOnlyTests: XCTestCase {
    private let source = "let first = 1\n    let second = 2   // note\n\nlet third = [1, 2]\n"

    private func editor(_ text: String, _ language: Language = .code(.swift), partial: Bool = false) -> EditorView {
        if case .code(let code) = language { XCTAssertNotNil(QuerySet.get(code)) }
        let view = EditorView()
        view.setFrameSize(NSSize(width: 720, height: 480))
        view.load(TextBuffer(string: text), language: language, partial: partial)
        return view
    }

    private func text(_ view: EditorView) -> String { String(decoding: view.buffer.data(), as: UTF8.self) }

    func testSearchPreviewKeepsThePanelMarginTransparent() {
        let panel = Popup.Panel(size: NSSize(width: 520, height: 440))
        let preview = EditorView()
        preview.readOnly = true
        panel.content = preview
        XCTAssertEqual(panel.backgroundColor.alphaComponent, 0)
        preview.isHidden = true   // switching back to Files
        XCTAssertEqual(panel.backgroundColor.alphaComponent, 0)
    }

    /// Every command that changes text, each from a caret inside the second line and again with a selection.
    private func everyEdit(_ view: EditorView) -> [(String, () -> Void)] {
        [
            ("insertText", { view.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0)) }),
            ("insertNewline", { view.insertNewline(nil) }),
            ("insertTab", { view.insertTab(nil) }),
            ("insertBacktab", { view.insertBacktab(nil) }),
            ("deleteBackward", { view.deleteBackward(nil) }),
            ("deleteForward", { view.deleteForward(nil) }),
            ("deleteWordBackward", { view.deleteWordBackward(nil) }),
            ("deleteWordForward", { view.deleteWordForward(nil) }),
            ("deleteToBeginningOfLine", { view.deleteToBeginningOfLine(nil) }),
            ("deleteToEndOfLine", { view.deleteToEndOfLine(nil) }),
            ("deleteLine", { view.deleteLine(nil) }),
            ("duplicateLine", { view.duplicateLine(nil) }),
            ("moveLineUp", { view.moveLineUp(nil) }),
            ("moveLineDown", { view.moveLineDown(nil) }),
            ("joinLines", { view.joinLines(nil) }),
            ("startNewLine", { view.startNewLine(nil) }),
            ("toggleComment", { view.toggleComment(nil) }),
            ("toggleBlockComment", { view.toggleBlockComment(nil) }),
            ("paste", { view.paste(text: "pasted\ntext") }),
            ("cut", { view.removeCopied() }),
            ("replace", { view.replace(Pos(0, 0), Pos(0, 3), with: "var") }),
        ]
    }

    private func assertNothingChanges(_ view: EditorView, _ text: String, file: StaticString = #filePath, line: UInt = #line) {
        for selecting in [false, true] {
            for (name, command) in everyEdit(view) {
                view.moveToBeginningOfDocument(nil)
                view.moveDown(nil)
                view.moveWordRight(nil)
                if selecting { view.moveWordRightAndModifySelection(nil) }
                command()
                XCTAssertEqual(self.text(view), text, name + (selecting ? " with a selection" : ""), file: file, line: line)
            }
        }
        XCTAssertFalse(view.isDirty, file: file, line: line)
    }

    func testEveryEditingCommandChangesAWritableFile() {
        // The list above is worth something only if each command in it does change text when it may.
        for selecting in [false, true] {
            for (name, _) in everyEdit(editor(source)) {
                let view = editor(source)
                view.moveDown(nil)
                view.moveWordRight(nil)
                if selecting { view.moveWordRightAndModifySelection(nil) }
                everyEdit(view).first { $0.0 == name }!.1()
                XCTAssertNotEqual(text(view), source, name + (selecting ? " with a selection" : ""))
            }
        }
    }

    func testATextReadInexactlyIsNotChangedByAnyCommand() {
        let view = editor(source)
        view.readOnly = true
        assertNothingChanges(view, source)
    }

    func testAFileThatCannotBeWrittenIsNotChangedByAnyCommand() {
        let view = editor(source)
        view.fileReadOnly = true
        assertNothingChanges(view, source)
        view.fileReadOnly = false
        view.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertNotEqual(text(view), source)   // writable again once the file is
    }

    func testNothingIsChangedWhileOnlyTheStartOfAFileIsLoaded() {
        let view = editor(source, partial: true)
        XCTAssertTrue(view.isLoading)
        assertNothingChanges(view, source)
    }

    func testSeveralCaretsChangeNothingEither() {
        let view = editor(source)
        view.readOnly = true
        view.debugCarets("add:2:5")
        view.debugCarets("add:4:1")
        view.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        view.deleteLine(nil)
        view.paste(text: "a\nb\nc")
        XCTAssertEqual(text(view), source)
    }

    func testUndoAndRedoDoNotMoveAReadOnlyText() {
        let view = editor(source)
        view.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        let edited = text(view)
        view.readOnly = true
        view.undo(nil)
        XCTAssertEqual(text(view), edited)
        view.readOnly = false
        view.undo(nil)
        XCTAssertEqual(text(view), source)
        view.readOnly = true
        view.redo(nil)
        XCTAssertEqual(text(view), source)
    }

    func testReplaceAllChangesNothing() {
        let view = editor(source)
        view.readOnly = true
        view.setSearch(SearchQuery(text: "let"), scope: nil)
        view.replaceAll(with: "var")
        XCTAssertEqual(text(view), source)
    }

    // MARK: The table over a read-only file

    private let trails = "id,name,km\n1,Eagle Ridge,12.4\n2,Lakeside Loop,5.1\n"

    private func sheet(_ text: String) -> Sheet {
        let view = editor(text, .plain)
        let sheet = Sheet(editor: view, separator: 44)
        sheet.canvas.setFrameSize(NSSize(width: 720, height: 480))
        return sheet
    }

    func testTheTableChangesNothingInAReadOnlyFile() {
        let s = sheet(trails)
        s.editor.readOnly = true
        let changes: [(String, () -> Void)] = [
            ("set", { s.set(row: 0, column: 1, to: "Other") }),
            ("retitle", { s.retitle(column: 1, to: "title") }),
            ("clear", { s.select(Sheet.Cell(row: 0, column: 0)); s.select(Sheet.Cell(row: 1, column: 2), extending: true); s.clear() }),
            ("paste", { s.select(Sheet.Cell(row: 0, column: 0)); s.paste("9\tnine\n8\teight") }),
            ("add below", { s.add(below: true) }),
            ("add above", { s.add(below: false) }),
            ("delete rows", { s.delete(rows: IndexSet(integer: 0)) }),
            ("duplicate", { s.duplicate() }),
            ("move rows", { s.select(Sheet.Cell(row: 0, column: 0)); s.moveRows(1) }),
            ("insert column", { s.insertColumn(at: 1) }),
            ("delete column", { s.deleteColumn(1) }),
        ]
        for (name, change) in changes {
            change()
            XCTAssertEqual(text(s.editor), trails, name)
        }
        XCTAssertEqual(s.order.count, 2)
        XCTAssertEqual(s.titles, ["id", "name", "km"])
        XCTAssertFalse(s.editor.isDirty)
    }

    func testViewOnlyActionsOfTheTableStillWorkOnAReadOnlyFile() {
        let s = sheet(trails)
        s.editor.readOnly = true
        s.sort(column: 2)
        XCTAssertEqual(s.values(row: 0)[1], "Lakeside Loop")
        s.hide(column: 0)
        XCTAssertTrue(s.hidden.contains(0))
        s.select(Sheet.Cell(row: 0, column: 1))
        XCTAssertEqual(s.chosenText, "Lakeside Loop")
        XCTAssertEqual(text(s.editor), trails)
    }
}
