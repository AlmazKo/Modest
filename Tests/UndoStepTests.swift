import XCTest
@testable import Modest

/// What one Undo takes back: typing runs together into a step, and anything else between two keys ends the run.
@MainActor
final class UndoStepTests: XCTestCase {
    private func editor(_ text: String = "") -> EditorView {
        let view = EditorView()
        view.setFrameSize(NSSize(width: 720, height: 480))
        view.load(TextBuffer(string: text), language: .plain)
        return view
    }

    private func text(_ view: EditorView) -> String { String(decoding: view.buffer.data(), as: UTF8.self) }
    private func type(_ view: EditorView, _ string: String) {
        for character in string { view.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0)) }
    }

    func testCharactersTypedOneAfterAnotherAreOneStep() {
        let view = editor()
        type(view, "hello world")
        view.undo(nil)
        XCTAssertEqual(text(view), "")
        view.redo(nil)
        XCTAssertEqual(text(view), "hello world")
    }

    func testALineBreakEndsTheRun() {
        let view = editor()
        type(view, "one")
        view.insertNewline(nil)
        type(view, "two")
        view.undo(nil)
        XCTAssertEqual(text(view), "one\n")
        view.undo(nil)
        XCTAssertEqual(text(view), "one")
        view.undo(nil)
        XCTAssertEqual(text(view), "")
    }

    func testMovingTheCaretEndsTheRun() {
        let view = editor()
        type(view, "ab")
        view.moveLeft(nil)
        type(view, "cd")
        XCTAssertEqual(text(view), "acdb")
        view.undo(nil)
        XCTAssertEqual(text(view), "ab")
        view.undo(nil)
        XCTAssertEqual(text(view), "")
    }

    func testMovingAwayAndBackStillEndsTheRun() {
        let view = editor()
        type(view, "ab")
        view.moveLeft(nil)
        view.moveRight(nil)
        type(view, "c")
        view.undo(nil)
        XCTAssertEqual(text(view), "ab")
    }

    func testADeletionIsAStepOfItsOwnBetweenTwoRuns() {
        let view = editor()
        type(view, "abc")
        view.deleteBackward(nil)
        type(view, "d")
        XCTAssertEqual(text(view), "abd")
        view.undo(nil)
        XCTAssertEqual(text(view), "ab")
        view.undo(nil)
        XCTAssertEqual(text(view), "abc")
        view.undo(nil)
        XCTAssertEqual(text(view), "")
    }

    func testTypingOverASelectionIsItsOwnStepAndReturnsTheSelection() {
        let view = editor("hello world")
        view.moveWordRightAndModifySelection(nil)
        type(view, "X")
        type(view, "yz")
        XCTAssertEqual(text(view), "Xyz world")
        view.undo(nil)
        XCTAssertEqual(text(view), "X world")
        view.undo(nil)
        XCTAssertEqual(text(view), "hello world")
        XCTAssertEqual(view.caretSummary, "1:1-1:6")
    }

    func testANewEditAfterUndoLeavesNothingToRedo() {
        let view = editor()
        type(view, "one")
        view.insertNewline(nil)
        view.undo(nil)
        type(view, "!")
        view.redo(nil)
        XCTAssertEqual(text(view), "one!")
    }

    func testUndoBackToTheSavedTextMakesTheFileCleanAgain() {
        let view = editor("saved")
        XCTAssertFalse(view.isDirty)
        type(view, "x")
        XCTAssertTrue(view.isDirty)
        view.undo(nil)
        XCTAssertFalse(view.isDirty)
        view.redo(nil)
        XCTAssertTrue(view.isDirty)
    }

    func testLoadingAnotherTextEmptiesTheHistory() {
        let view = editor("one")
        type(view, "x")
        view.load(TextBuffer(string: "two"), language: .plain)
        view.undo(nil)
        XCTAssertEqual(text(view), "two")
        XCTAssertFalse(view.isDirty)
    }

    func testTypingAtSeveralCaretsRunsTogetherTheSameWay() {
        let view = editor("a\nb")
        view.debugCarets("add:2:1")
        for character in "xy" { view.doCommand(by: #selector(NSResponder.moveToEndOfLine(_:))); _ = character }
        view.insertText("1", replacementRange: NSRange(location: NSNotFound, length: 0))
        view.insertText("2", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(text(view), "a12\nb12")
        view.undo(nil)
        XCTAssertEqual(text(view), "a\nb")
    }
}
