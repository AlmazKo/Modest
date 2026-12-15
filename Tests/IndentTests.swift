import XCTest
@testable import Modest

/// The indent a file is given: read from how the file is already indented, else the language's habit; and the
/// line comment, which is put at that indent.
@MainActor
final class IndentTests: XCTestCase {
    private func editor(_ text: String, _ language: Language = .plain) -> EditorView {
        if case .code(let code) = language { XCTAssertNotNil(QuerySet.get(code)) }
        let view = EditorView()
        view.setFrameSize(NSSize(width: 720, height: 480))
        view.load(TextBuffer(string: text), language: language)
        return view
    }

    private func text(_ view: EditorView) -> String { String(decoding: view.buffer.data(), as: UTF8.self) }

    /// What Tab puts at the start of an empty last line: one step of the file's indent.
    private func step(_ source: String, _ language: Language = .plain) -> String {
        let view = editor(source + "\n", language)
        view.moveToEndOfDocument(nil)
        view.insertTab(nil)
        return String(text(view).dropFirst(source.count + 1))
    }

    // MARK: The step of the indent

    func testTheStepIsTheOneTheFileIsIndentedBy() {
        XCTAssertEqual(step("a\n  b\n    c\n  d"), "  ")
        XCTAssertEqual(step("a\n    b\n        c\n    d"), "    ")
        XCTAssertEqual(step("a\n   b\n      c"), "   ")
        XCTAssertEqual(step("a\n        b\n                c"), "        ")
    }

    func testTheCommonestStepWinsAndOfEqualOnesTheSmaller() {
        XCTAssertEqual(step("a\n    b\n        c\n            d\n  x"), "    ")
        XCTAssertEqual(step("a\n  b\nc\n    d"), "  ")
    }

    func testOnlyStepsInwardCountNotTheWayBackOut() {
        // Three levels of two in, then one jump of six back out to the margin and a single four.
        XCTAssertEqual(step("a\n  b\n    c\n      d\ne\n    f"), "  ")
    }

    func testAStepThatIsNoIndentSizeIsIgnored() {
        // Continuation lines aligned under a bracket are not an indent: 5 and 7 are not steps.
        XCTAssertEqual(step("call(a,\n     b)\nnext(aaa,\n       b)\nif x:\n    y"), "    ")
    }

    func testBlankLinesAreNotLevels() {
        XCTAssertEqual(step("a\n    b\n\n    c\n\n        d"), "    ")
    }

    func testAFileIndentedWithTabsGetsTabs() {
        XCTAssertEqual(step("a\n\tb\n\t\tc"), "\t")
        // Tabs in most lines, spaces in one: still tabs.
        XCTAssertEqual(step("a\n\tb\n\tc\n\td\n  e"), "\t")
        // Spaces in most, a stray tab: spaces.
        XCTAssertEqual(step("a\n  b\nc\n  d\ne\n  f\n\tg"), "  ")
    }

    func testAFileWithNoIndentTakesTheLanguagesHabit() {
        XCTAssertEqual(step("x = 1\ny = 2"), "  ")
        XCTAssertEqual(step("package main\n\nimport \"fmt\"", .code(.go)), "\t")
        XCTAssertEqual(step("import os", .code(.python)), String(repeating: " ", count: CodeLanguage.python.indent))
        XCTAssertEqual(step("let a = 1", .code(.swift)), String(repeating: " ", count: CodeLanguage.swift.indent))
    }

    func testWhatTheFileDoesOutweighsTheLanguagesHabit() {
        XCTAssertEqual(step("package main\n\nfunc main() {\n  x := 1\n  if x > 0 {\n    y()\n  }\n}", .code(.go)), "  ")
        XCTAssertEqual(step("def f():\n  return 1", .code(.python)), "  ")
    }

    func testANewLineAfterAnOpeningBracketGoesOneStepIn() {
        let view = editor("func f() {\n        let a = 1\n}\nfunc g() {", .code(.swift))
        view.moveToEndOfDocument(nil)
        view.insertNewline(nil)
        XCTAssertTrue(text(view).hasSuffix("func g() {\n        "), text(view))
    }

    // MARK: The line comment

    func testALineCommentGoesAtTheShallowestIndentOfTheLines() {
        let view = editor("    first\n\n        second\n    third", .code(.swift))
        view.selectAll(nil)
        view.toggleComment(nil)
        XCTAssertEqual(text(view), "    // first\n\n    //     second\n    // third")
        view.selectAll(nil)
        view.toggleComment(nil)
        XCTAssertEqual(text(view), "    first\n\n        second\n    third")
    }

    func testEveryLanguageCommentsWithItsOwnMarker() {
        for (language, marker) in [(CodeLanguage.swift, "//"), (.python, "#"), (.yaml, "#"), (.sql, "--"), (.go, "//")] {
            let view = editor("value", .code(language))
            view.toggleComment(nil)
            XCTAssertEqual(text(view), marker + " value", language.rawValue)
        }
    }

    func testUncommentingTakesTheMarkerAndOneSpaceAndNoMore() {
        let view = editor("//tight\n//  two spaces\n// one", .code(.swift))
        view.selectAll(nil)
        view.toggleComment(nil)
        XCTAssertEqual(text(view), "tight\n two spaces\none")
    }

    func testLinesAreCommentedUnlessEveryOneAlreadyIs() {
        let view = editor("// a\nb", .code(.swift))
        view.selectAll(nil)
        view.toggleComment(nil)
        XCTAssertEqual(text(view), "// // a\n// b")
    }

    func testWithoutASelectionTheCaretsLineIsCommentedAndTheCaretStepsDown() {
        let view = editor("one\ntwo\nthree", .code(.swift))
        view.toggleComment(nil)
        XCTAssertEqual(text(view), "// one\ntwo\nthree")
        XCTAssertTrue(view.caretSummary.hasPrefix("2:"), view.caretSummary)
        view.toggleComment(nil)
        view.toggleComment(nil)
        XCTAssertEqual(text(view), "// one\n// two\n// three")
        view.undo(nil)
        XCTAssertEqual(text(view), "// one\n// two\nthree")
    }

    func testMarkdownTextIsWrappedInABlockCommentALineAtATime() {
        let view = editor("first\n\n  second", .markdown)
        view.selectAll(nil)
        view.toggleComment(nil)
        XCTAssertEqual(text(view), "<!-- first -->\n\n  <!-- second -->")
        view.selectAll(nil)
        view.toggleComment(nil)
        XCTAssertEqual(text(view), "first\n\n  second")
    }

    func testABlankSelectionIsLeftAlone() {
        let view = editor("\n\n", .code(.swift))
        view.selectAll(nil)
        view.toggleComment(nil)
        XCTAssertEqual(text(view), "\n\n")
        XCTAssertFalse(view.isDirty)
    }
}
