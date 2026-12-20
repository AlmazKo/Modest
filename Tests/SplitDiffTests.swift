import AppKit
import XCTest
@testable import Modest

final class SplitDiffTests: XCTestCase {
    private func patch(_ text: String) -> CommitDiff {
        CommitDiff(lines: TextBuffer(string: text).lines)
    }

    func testUnequalRunsAndHunkBoundaries() {
        let diff = patch("""
        @@ -9,4 +9,3 @@
         same
        -old
        -extra
        +new
         context
        @@ -101 +100,0 @@
        -deleted
        @@ -300,0 +300 @@
        +inserted
        """)
        let split = CommitDiff.Split(diff)
        XCTAssertEqual(split.left.indices, [0, 1, 2, 4, 5, -1])
        XCTAssertEqual(split.right.indices, [0, 3, -1, 4, -1, 6])
        XCTAssertEqual(split.positions, [0, 1, 2, 1, 3, 4, 5])
        XCTAssertEqual(split.breaks, IndexSet([4, 5]))
        XCTAssertEqual(split.right.marks[1], [0..<3])
        XCTAssertEqual(split.left.lines[4], Array("deleted".utf16))
        XCTAssertEqual(split.right.lines[5], Array("inserted".utf16))
    }

    func testWrappingReservesTheSameHeightOnBothSides() {
        let split = CommitDiff.Split(patch("@@ -1,3 +1,3 @@\n-abcdefghijklm\n-a\n+X\n+0123456789\n tail"))
        let a = WrapLayout(lines: split.left.lines, cols: 4, alongside: split.right.lines) { _ in nil }
        let b = WrapLayout(lines: split.right.lines, cols: 4, alongside: split.left.lines) { _ in nil }
        XCTAssertEqual(a.totalRows, 8)
        XCTAssertEqual(a.totalRows, b.totalRows)
        XCTAssertEqual(a.rowTop(2), b.rowTop(2))
        XCTAssertEqual(a.lineAt(row: 6).line, 1)
        XCTAssertEqual(b.lineAt(row: 3).line, 0)
    }

    @MainActor func testCopySkipsGapsButKeepsSourceBlankLinesAndTabs() {
        let source = EditorView()
        let diff = patch("@@ -1,3 +1,5 @@\n+first\n same\n \n-\told\n+\tnew\n+last")
        source.showPatch(diff)
        let split = SplitDiff(CommitDiff.Split(diff), original: source)
        XCTAssertTrue(split.left.readOnly && split.right.readOnly)
        split.left.selectAll(nil)
        XCTAssertEqual(split.left.copiedText, "same\n\n\told")
        split.right.selectAll(nil)
        XCTAssertEqual(split.right.copiedText, "first\nsame\n\n\tnew\nlast")
        XCTAssertEqual(source.buffer.lines, diff.lines)
    }

    @MainActor func testFindVisitsBothRevisionsAndCountsContextOnce() {
        let source = EditorView()
        source.setFrameSize(NSSize(width: 720, height: 190))
        let diff = patch("@@ -1,2 +1,2 @@\n-valueBefore\n+valueAfter\n value")
        source.showPatch(diff)
        let split = SplitDiff(CommitDiff.Split(diff), original: source)
        source.setSearch(SearchQuery(text: "value"))
        XCTAssertEqual(source.matches.count, 3)
        XCTAssertEqual(split.left.matches.count, 2)
        XCTAssertEqual(split.right.matches.count, 2)
        source.findNext(backwards: false)
        XCTAssertEqual(split.left.selectedText, "value")
        source.findNext(backwards: false)
        XCTAssertNil(split.left.selectedText)
        XCTAssertEqual(split.right.selectedText, "value")
        source.findNext(backwards: true)
        XCTAssertEqual(split.left.selectedText, "value")
        split.detach()
        XCTAssertEqual(source.currentMatch, 0)
        XCTAssertEqual(source.selectedText, "value")
    }

    @MainActor func testScrollAndCaretSurviveChangingLayout() {
        let source = EditorView()
        source.setFrameSize(NSSize(width: 820, height: 190))
        let rows = (1...140).map { "-before\($0)" } + (1...140).map { "+after\($0)" }
        let diff = patch("@@ -1,140 +1,140 @@\n" + rows.joined(separator: "\n"))
        source.showPatch(diff)
        source.restore(line: 175, column: 3, top: 170)
        let split = SplitDiff(CommitDiff.Split(diff), original: source)
        XCTAssertEqual(split.right.place.top, 30)
        XCTAssertEqual(split.left.place.top, 30)
        split.left.debugScroll(toLine: 70)
        XCTAssertEqual(split.right.place.top, 69)
        split.detach()
        XCTAssertEqual(source.place.top, 209)
        XCTAssertEqual(source.place.line, 175)
        XCTAssertEqual(source.place.column, 3)
    }

    @MainActor func testViewMenuExposesTheSameUnboundCommand() {
        final class Delegate: NSObject, NSMenuDelegate {}
        let menu = MainMenu().build(delegate: Delegate(), keymap: .idea).main
        let view = menu.items.first { $0.title == String(localized: .menuView) }?.submenu
        let command = Command.toggleSideBySide
        XCTAssertEqual(view?.items.first { $0.action == command.selector }?.title, "Side by Side")
        for map in Keymap.builtIn { XCTAssertNil(map[command]) }
    }
}
