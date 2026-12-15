import XCTest
@testable import Modest

/// Rollback in the change popup: the lines of HEAD come back, whichever kind the change is and wherever it stands.
@MainActor
final class ChangeRollbackTests: XCTestCase {
    private func editor(_ text: String, head: String) -> EditorView {
        let view = EditorView()
        view.setFrameSize(NSSize(width: 720, height: 480))
        view.load(TextBuffer(string: text), language: .plain)
        view.setBaseline(TextBuffer(string: head).lines)
        return view
    }

    private func text(_ view: EditorView) -> String { String(decoding: view.buffer.data(), as: UTF8.self) }

    /// Rolls back the change marked at `line`, checks the text is HEAD's, and that one Undo brings the change back.
    private func assertRollback(_ now: String, head: String, at line: Int, file: StaticString = #filePath, lineNumber: UInt = #line) {
        let view = editor(now, head: head)
        view.showChange(at: line)
        XCTAssertFalse(view.peekSummary.isEmpty, "no change is marked at line \(line + 1): \(view.changeSummary)", file: file, line: lineNumber)
        view.debugPeek("rollback")
        XCTAssertEqual(text(view), head, file: file, line: lineNumber)
        XCTAssertTrue(view.peekSummary.isEmpty, "the popup stays open", file: file, line: lineNumber)
        view.undo(nil)
        XCTAssertEqual(text(view), now, "undone", file: file, line: lineNumber)
    }

    func testChangedLinesGoBackToWhatTheyWere() {
        assertRollback("a\nB\nc", head: "a\nb\nc", at: 1)
        assertRollback("A\nb\nc", head: "a\nb\nc", at: 0)
        assertRollback("a\nb\nC", head: "a\nb\nc", at: 2)
        assertRollback("a\nX\nY\nd", head: "a\nb\nc\nd", at: 1)
        assertRollback("a\nX\nd", head: "a\nb\nc\nd", at: 1)        // two lines became one
        assertRollback("a\nX\nY\nZ\nd", head: "a\nb\nd", at: 2)     // one became three
    }

    func testAddedLinesGoWithTheLineBreakThatHeldThem() {
        assertRollback("a\nnew\nb", head: "a\nb", at: 1)
        assertRollback("new\na\nb", head: "a\nb", at: 0)
        assertRollback("a\nb\nnew", head: "a\nb", at: 2)             // the last line: the break before it goes
        assertRollback("a\nn1\nn2\nb", head: "a\nb", at: 2)
        assertRollback("a\nb\n", head: "a\nb", at: 2)                // only a final line break was added
    }

    func testDeletedLinesComeBackWhereTheyWere() {
        assertRollback("a\nc", head: "a\nb\nc", at: 1)
        assertRollback("b\nc", head: "a\nb\nc", at: 0)
        assertRollback("a\nd", head: "a\nb\nc\nd", at: 1)
    }

    func testOnlyTheChangeUnderThePopupIsRolledBack() {
        let view = editor("A\nb\nC", head: "a\nb\nc")
        view.showChange(at: 2)
        view.debugPeek("rollback")
        XCTAssertEqual(text(view), "A\nb\nc")
    }

    func testAFileOutsideVersionControlMarksNothing() {
        let view = EditorView()
        view.setFrameSize(NSSize(width: 720, height: 480))
        view.load(TextBuffer(string: "a\nb"), language: .plain)
        view.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(view.changeSummary, "")
        view.showChange(at: 0)
        XCTAssertTrue(view.peekSummary.isEmpty)
    }
}
