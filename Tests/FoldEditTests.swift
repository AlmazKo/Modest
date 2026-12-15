import XCTest
@testable import Modest

/// Folded blocks while the text is edited and the caret moves: a block below an edit keeps its lines, a block the
/// edit touches opens, and the caret is never left inside what is hidden.
@MainActor
final class FoldEditTests: XCTestCase {
    private let source = "func a() {\n    one()\n    two()\n}\n\nfunc b() {\n    three()\n    four()\n}\n"

    private func editor(_ text: String? = nil) -> EditorView {
        XCTAssertNotNil(QuerySet.get(.swift))
        let view = EditorView()
        view.setFrameSize(NSSize(width: 720, height: 480))
        view.load(TextBuffer(string: text ?? source), language: .code(.swift))
        return view
    }

    private func text(_ view: EditorView) -> String { String(decoding: view.buffer.data(), as: UTF8.self) }
    /// "1-3 6-8": the folded blocks, first and last line of each.
    private func folds(_ view: EditorView) -> String { String(view.foldSummary.components(separatedBy: " rows ")[0]) }
    private func go(_ view: EditorView, line: Int) {
        view.moveToBeginningOfDocument(nil)
        for _ in 1..<line { view.moveDown(nil) }
    }

    func testFoldTakesTheBlockTheCaretsLineOpensElseTheOneAroundIt() {
        let view = editor()
        go(view, line: 6)
        view.foldCollapse(nil)
        XCTAssertEqual(folds(view), "6-8")
        view.foldExpand(nil)
        XCTAssertEqual(folds(view), "")
        go(view, line: 7)                       // inside the block: the same block
        view.foldCollapse(nil)
        XCTAssertEqual(folds(view), "6-8")
    }

    func testTheClosingBraceStaysInSight() {
        let view = editor()
        view.foldCollapse(nil)
        XCTAssertEqual(folds(view), "1-3")      // line 4, the brace, is not in it
    }

    func testTheCaretInsideAFoldedBlockComesToTheEndOfItsFirstLine() {
        let view = editor()
        go(view, line: 7)
        view.foldCollapse(nil)
        XCTAssertEqual(view.caretSummary, "6:11")
    }

    func testExpandOpensOnlyFromTheBlocksFirstLine() {
        let view = editor()
        go(view, line: 6)
        view.foldCollapse(nil)
        go(view, line: 1)
        view.foldExpand(nil)
        XCTAssertEqual(folds(view), "6-8")
        go(view, line: 6)
        view.foldExpand(nil)
        XCTAssertEqual(folds(view), "")
    }

    func testABlockBelowAnEditMovesWithItsLines() {
        let view = editor()
        go(view, line: 6)
        view.foldCollapse(nil)
        view.moveToBeginningOfDocument(nil)
        view.insertNewline(nil)
        XCTAssertEqual(folds(view), "7-9")
        view.insertNewline(nil)
        XCTAssertEqual(folds(view), "8-10")
        view.deleteBackward(nil)
        view.deleteBackward(nil)
        XCTAssertEqual(folds(view), "6-8")
        XCTAssertEqual(text(view), source)
    }

    func testABlockAboveAnEditStaysWhereItIs() {
        let view = editor()
        view.foldCollapse(nil)
        go(view, line: 6)
        view.insertNewline(nil)
        view.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(folds(view), "1-3")
    }

    func testTypingInTheFirstLineOfAFoldedBlockLeavesItFolded() {
        let view = editor()
        view.foldCollapse(nil)
        view.moveToBeginningOfDocument(nil)
        view.insertText("@", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(folds(view), "1-3")
        XCTAssertTrue(text(view).hasPrefix("@func a() {\n    one()"))
    }

    func testAnEditThatReachesIntoAFoldedBlockOpensIt() {
        let view = editor()
        view.foldCollapse(nil)
        view.moveToBeginningOfDocument(nil)
        view.moveToEndOfLine(nil)
        view.insertNewline(nil)                 // a new line pushed into the block's first hidden line
        XCTAssertEqual(folds(view), "")
    }

    func testDeletingTheFirstLineOfAFoldedBlockLeavesNoBlockHidden() {
        let view = editor()
        go(view, line: 6)
        view.foldCollapse(nil)
        view.deleteLine(nil)
        XCTAssertEqual(folds(view), "")
        XCTAssertTrue(text(view).contains("three()"))   // what was hidden is still text, and now in sight
    }

    func testUndoOfAnEditAboveMovesTheFoldBack() {
        let view = editor()
        go(view, line: 6)
        view.foldCollapse(nil)
        view.moveToBeginningOfDocument(nil)
        view.insertNewline(nil)
        view.undo(nil)
        XCTAssertEqual(text(view), source)
        XCTAssertEqual(folds(view), "6-8")
    }

    func testCollapseAllFoldsEveryBlockAndExpandAllOpensThem() {
        let view = editor("func a() {\n    if x {\n        one()\n    }\n}\n\nfunc b() {\n    two()\n}\n")
        view.foldCollapseAll(nil)
        XCTAssertEqual(folds(view), "1-4 2-3 7-8")
        view.foldExpandAll(nil)
        XCTAssertEqual(folds(view), "")
    }

    func testFoldingAgainOnAFoldedBlockTakesTheNextOneOut() {
        let view = editor("func a() {\n    if x {\n        one()\n    }\n}\n")
        go(view, line: 2)
        view.foldCollapse(nil)
        XCTAssertEqual(folds(view), "2-3")
        view.foldCollapse(nil)
        XCTAssertTrue(folds(view).contains("1-4"), folds(view))
    }

    func testLoadingAnotherTextForgetsTheFolds() {
        let view = editor()
        view.foldCollapse(nil)
        view.load(TextBuffer(string: source), language: .code(.swift))
        XCTAssertEqual(folds(view).replacingOccurrences(of: " ", with: ""), "")
    }

    func testALineWithNothingUnderItFoldsTheBlockAroundItOrNothing() {
        let view = editor("let a = 1\nlet b = 2\n")
        view.foldCollapse(nil)
        XCTAssertEqual(folds(view), "")
        XCTAssertEqual(text(view), "let a = 1\nlet b = 2\n")
    }
}
