import XCTest
@testable import Modest

/// Copy, Cut and Paste in the editor: what goes to the clipboard and what the text becomes. The system clipboard
/// is the user's and is not touched: the tests take `copiedText` and give `paste(_:)` its text.
@MainActor
final class ClipboardTests: XCTestCase {
    private func editor(_ text: String) -> EditorView {
        let view = EditorView()
        view.setFrameSize(NSSize(width: 720, height: 480))
        view.load(TextBuffer(string: text), language: .plain)
        return view
    }

    private func text(_ view: EditorView) -> String { String(decoding: view.buffer.data(), as: UTF8.self) }

    func testCopyTakesTheSelection() {
        let view = editor("hello world\nsecond")
        view.moveWordRightAndModifySelection(nil)
        XCTAssertEqual(view.copiedText, "hello")
        view.moveToEndOfLineAndModifySelection(nil)
        view.moveDownAndModifySelection(nil)
        XCTAssertEqual(view.copiedText, "hello world\nsecond")
        XCTAssertEqual(text(view), "hello world\nsecond")
    }

    func testCopyWithNothingSelectedTakesTheCaretsWholeLine() {
        let view = editor("one\n  two\nthree")
        view.moveDown(nil)
        view.moveRight(nil)
        XCTAssertEqual(view.copiedText, "  two\n")
        view.moveDown(nil)
        XCTAssertEqual(view.copiedText, "three\n")   // the last line has no line break of its own; the copy has
    }

    func testCutRemovesTheSelectionAndOneUndoReturnsIt() {
        let view = editor("hello world")
        view.moveWordRightAndModifySelection(nil)
        view.removeCopied()
        XCTAssertEqual(text(view), " world")
        view.undo(nil)
        XCTAssertEqual(text(view), "hello world")
    }

    func testCutWithNothingSelectedRemovesTheLineAndPasteReturnsItAsALine() {
        let view = editor("one\ntwo\nthree")
        view.moveDown(nil)
        let cut = view.copiedText
        view.removeCopied()
        XCTAssertEqual(text(view), "one\nthree")
        view.moveToBeginningOfDocument(nil)
        view.paste(text: cut)
        XCTAssertEqual(text(view), "two\none\nthree")
        view.undo(nil)
        view.undo(nil)
        XCTAssertEqual(text(view), "one\ntwo\nthree")
    }

    func testPasteReplacesTheSelection() {
        let view = editor("hello world")
        view.moveWordRightAndModifySelection(nil)
        view.paste(text: "goodbye,\ncruel")
        XCTAssertEqual(text(view), "goodbye,\ncruel world")
        XCTAssertEqual(view.caretSummary, "2:6")
        view.undo(nil)
        XCTAssertEqual(text(view), "hello world")
    }

    func testSeveralCaretsCopyALineEachInTheTextsOrder() {
        let view = editor("a\nb\nc")
        view.debugCarets("add:3:1")
        XCTAssertEqual(view.copiedText, "a\nc")
    }

    func testSeveralCaretsWithSelectionsCopyEachSelection() {
        let view = editor("alpha beta\ngamma delta")
        view.debugCarets("add:2:1")
        view.doCommand(by: #selector(NSResponder.moveWordRightAndModifySelection(_:)))
        XCTAssertEqual(view.copiedText, "alpha\ngamma")
    }

    func testAsManyPastedLinesAsCaretsGoOneToEach() {
        let view = editor("a\nb\nc")
        view.debugCarets("add:3:1")
        view.paste(text: "X\nY")
        XCTAssertEqual(text(view), "Xa\nb\nYc")
        view.undo(nil)
        XCTAssertEqual(text(view), "a\nb\nc")
        XCTAssertEqual(view.caretSummary.split(separator: " ").count, 2)
    }

    func testAnyOtherPastedTextGoesWholeToEveryCaret() {
        let view = editor("a\nb\nc")
        view.debugCarets("add:3:1")
        view.paste(text: "Z")
        XCTAssertEqual(text(view), "Za\nb\nZc")
        view.undo(nil)
        view.paste(text: "1\n2\n3")
        XCTAssertEqual(text(view), "1\n2\n3a\nb\n1\n2\n3c")
        view.undo(nil)
        XCTAssertEqual(text(view), "a\nb\nc")
    }

    func testCutAtSeveralCaretsRemovesEachLineAsOneStep() {
        let view = editor("a\nb\nc\nd")
        view.debugCarets("add:3:1")
        XCTAssertEqual(view.copiedText, "a\nc")
        view.removeCopied()
        XCTAssertEqual(text(view), "b\nd")
        view.undo(nil)
        XCTAssertEqual(text(view), "a\nb\nc\nd")
    }

    func testWhatSeveralCaretsCopiedPastesBackToTheSameCarets() {
        let view = editor("left = 1\nright = 2")
        view.debugCarets("add:2:1")
        view.doCommand(by: #selector(NSResponder.moveWordRightAndModifySelection(_:)))
        let copied = view.copiedText
        view.doCommand(by: #selector(NSResponder.moveToEndOfLine(_:)))
        view.paste(text: " " + copied.replacingOccurrences(of: "\n", with: "\n "))
        XCTAssertEqual(text(view), "left = 1 left\nright = 2 right")
    }
}
