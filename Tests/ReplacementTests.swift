import XCTest
@testable import Modest

@MainActor
final class ReplacementTests: XCTestCase {
    private func editor(_ input: String, _ query: SearchQuery, end: Int? = nil) -> EditorView {
        let view = EditorView()
        view.load(TextBuffer(data: Data(input.utf8)), language: .plain)
        view.setSearch(query, scope: end.map { (Pos(0, 0), Pos(0, $0)) })
        view.findNext(backwards: false)
        return view
    }

    private func text(_ view: EditorView) -> String {
        String(decoding: view.buffer.data(), as: UTF8.self)
    }

    func testNavigationWrapsInBothDirections() {
        let view = editor("foo Foo foo", SearchQuery(text: "foo"))
        XCTAssertEqual(view.currentMatch, 0)
        view.findNext(backwards: true)
        XCTAssertEqual(view.currentMatch, 2)
        view.findNext(backwards: false)
        XCTAssertEqual(view.currentMatch, 0)
    }

    func testLiteralReplacementDoesNotExpandGroups() {
        let view = editor("foo Foo foo", SearchQuery(text: "foo"))
        view.replaceAll(with: "$1")
        XCTAssertEqual(text(view), "$1 $1 $1")
    }

    func testRegexGroupsAndLookbehind() {
        let view = editor("v12 v34", SearchQuery(text: #"(?<=v)(\d+)"#, regex: true))
        view.replaceAll(with: "[$1]")
        XCTAssertEqual(text(view), "v[12] v[34]")
    }

    func testReplaceAllIsOneUndoStepAndPreservesCRLF() {
        let original = "a\r\nb a\r\n"
        let view = editor(original, SearchQuery(text: "a"))
        view.replaceAll(with: "word")
        let replaced = "word\r\nb word\r\n"
        XCTAssertEqual(text(view), replaced)
        view.undo(nil)
        XCTAssertEqual(text(view), original)
        view.redo(nil)
        XCTAssertEqual(text(view), replaced)
    }

    func testRegexCaptureStopsAtScopeEnd() {
        let view = editor("12345", SearchQuery(text: #"(\d+)"#, regex: true), end: 3)
        XCTAssertEqual(view.matches, [Match(line: 0, start: 0, end: 3)])
        view.replaceAll(with: "[$1]")
        XCTAssertEqual(text(view), "[123]45")
    }

    func testReplaceCurrentUsesOriginalRegexContext() {
        let view = editor("x12 34!56", SearchQuery(text: #"(\d+)(?= |!)"#, regex: true))
        view.setSearch(SearchQuery(text: #"(\d+)(?= |!)"#, regex: true), scope: (Pos(0, 1), Pos(0, 7)))
        view.findNext(backwards: false)
        XCTAssertEqual(view.currentMatch, 1)
        view.replaceCurrent(with: "[$1]")
        XCTAssertEqual(text(view), "x12 [34]!56")
    }

    func testScopeGrowsAfterLongerReplacement() {
        let view = editor("aa aa aa", SearchQuery(text: "aa"), end: 5)
        view.replaceCurrent(with: "LONG")
        XCTAssertEqual(text(view), "LONG aa aa")
        view.replaceAll(with: "LONG")
        XCTAssertEqual(text(view), "LONG LONG aa")
    }

    func testMultilineScopeTracksUndoAndRedo() {
        let view = editor("aa aa aa", SearchQuery(text: "aa"), end: 5)
        view.replaceCurrent(with: "b\nc")
        XCTAssertEqual(view.matches, [Match(line: 1, start: 2, end: 4)])
        view.undo(nil)
        XCTAssertEqual(view.matches.count, 2)
        view.redo(nil)
        view.replaceAll(with: "X")
        XCTAssertEqual(text(view), "b\nc X aa")
    }

    func testScopeShrinksAfterDeletions() {
        let view = editor("aaa aaa aaa", SearchQuery(text: "aaa"), end: 7)
        view.replaceCurrent(with: "")
        view.replaceCurrent(with: "")
        XCTAssertEqual(text(view), "  aaa")
        view.replaceAll(with: "")
        XCTAssertEqual(text(view), "  aaa")
    }

    func testReplaceAllBeyondDisplayLimit() {
        let count = Searcher.limit + 3
        let view = editor(String(repeating: "x ", count: count), SearchQuery(text: "x"))
        XCTAssertEqual(view.matches.count, Searcher.limit)
        view.replaceAll(with: "y")
        XCTAssertEqual(view.buffer.data(), Data(String(repeating: "y ", count: count).utf8))
    }

    func testReplaceAllContinuesAcrossLinesWithinScopeAndUndoesOnce() {
        let prefix = String(repeating: "x", count: Searcher.limit - 1)
        let original = prefix + "\nxx\n\nx x"
        let view = editor(original, SearchQuery(text: "(x)", regex: true))
        view.setSearch(SearchQuery(text: "(x)", regex: true), scope: (Pos(0, 0), Pos(3, 1)))
        view.replaceAll(with: "$1y")
        let expected = String(repeating: "xy", count: Searcher.limit - 1) + "\nxyxy\n\nxy x"
        XCTAssertEqual(view.buffer.data(), Data(expected.utf8))
        view.undo(nil)
        XCTAssertEqual(view.buffer.data(), Data(original.utf8))
    }
}
