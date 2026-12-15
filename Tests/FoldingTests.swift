import XCTest
@testable import Modest

@MainActor
final class FoldingTests: XCTestCase {
    private func scanner(_ text: String, _ language: Language) -> FoldScanner {
        let lines = TextBuffer(string: text).lines
        let highlighter = Highlighter()
        highlighter.setLanguage(language, lines: lines)
        return FoldScanner(lines: lines, highlighter: highlighter)
    }

    func testGroupedImportsIncludeContinuationsAndSkipTrailingBlanks() {
        let scan = scanner("from lib import (\n    a,\n    b\n)\n\nimport other\n\nrun()", .code(.python))
        XCTAssertEqual(scan.defaults(imports: true, comments: false), [Fold(head: 0, last: 5)])
        XCTAssertNil(scan.end(5))
        XCTAssertEqual(scan.defaults(imports: false, comments: true), [])
    }

    func testCommentRunsAndBlockCommentsFoldOnce() {
        let scan = scanner("// one\n// two\n// three\nlet a = 1\n/* text\nend */\n/* single */", .code(.swift))
        XCTAssertEqual(scan.defaults(imports: false, comments: true), [Fold(head: 0, last: 2), Fold(head: 4, last: 5)])
        XCTAssertNil(scan.end(1))
        XCTAssertNil(scan.end(6))
    }

    func testIndentationExcludesClosingBraceAndTrailingBlanks() {
        let scan = scanner("if true {\n\n    work()\n\n    more()\n\n}", .code(.swift))
        XCTAssertEqual(scan.end(0), 4)
        XCTAssertNil(scan.end(1))
        XCTAssertNil(scan.end(2))
    }

    func testMarkdownParagraphStopsAtFence() {
        let scan = scanner("first\nsecond\n~~~\n# example\n~~~\n# Title\nbody", .markdown)
        XCTAssertEqual(scan.end(0), 1)
        XCTAssertEqual(scan.end(2), 4)
        XCTAssertNil(scan.end(3))
        XCTAssertNil(scan.end(4))
        XCTAssertEqual(scan.end(5), 6)
    }

    func testLanguageChangeInvalidatesFoldedRangesAndCachedMisses() {
        let view = EditorView()
        view.load(TextBuffer(string: "# Heading\nbody\n# Next"), language: .plain)
        view.foldCollapseAll(nil)
        XCTAssertTrue(view.foldSummary.contains("rows 3"))
        view.setLanguage(.markdown)
        view.foldCollapseAll(nil)
        XCTAssertTrue(view.foldSummary.contains("1-2 rows 2"))
        view.setLanguage(.plain)
        XCTAssertTrue(view.foldSummary.contains("rows 3"))
    }
}
