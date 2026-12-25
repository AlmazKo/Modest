import XCTest
@testable import Modest

/// The syntax errors a file is shown: where, what they say, and the languages that are never asked.
@MainActor
final class SyntaxErrorTests: XCTestCase {
    private func errors(_ text: String, _ language: CodeLanguage, expectErrors: Bool = false) -> [SyntaxError] {
        XCTAssertNotNil(QuerySet.get(language))
        let lines = TextBuffer(string: text).lines
        let highlighter = Highlighter()
        highlighter.setLanguage(.code(language), lines: lines)
        if expectErrors && highlighter.errors(lines).isEmpty {
            // A file with many errors can exhaust the synchronous parse budget.
            let parsed = expectation(description: "Initial parse")
            highlighter.onChange = { parsed.fulfill() }
            wait(for: [parsed], timeout: 3)
        }
        return highlighter.errors(lines)
    }

    private func places(_ found: [SyntaxError]) -> [String] { found.map { "\($0.start.line + 1):\($0.start.col + 1)" } }

    func testValidTextHasNoErrors() {
        XCTAssertTrue(errors("{\"a\": [1, 2, {\"b\": null}]}\n", .json).isEmpty)
        XCTAssertTrue(errors("a: 1\nb:\n  - x\n  - y\n", .yaml).isEmpty)
        XCTAssertTrue(errors("func f() -> Int {\n    return 1\n}\n", .swift).isEmpty)
        XCTAssertTrue(errors("def f(x):\n    return x + 1\n", .python).isEmpty)
        XCTAssertTrue(errors("", .json).isEmpty)
    }

    func testAnErrorIsPlacedWhereTheTextGoesWrong() {
        let found = errors("{\n  \"a\": 1,\n  \"b\": ,\n  \"c\": 3\n}\n", .json)
        XCTAssertEqual(places(found), ["3:7"])   // right after the colon, where the value should have been
        XCTAssertFalse(found[0].message.isEmpty)
    }

    func testTheMessageQuotesWhatWasNotExpectedOrNamesWhatIsMissing() {
        let unexpected = errors("{\"a\": 1 oops}\n", .json)
        XCTAssertEqual(unexpected.count, 1)
        XCTAssertTrue(unexpected[0].message.contains("oops"), unexpected[0].message)
        let missing = errors("{\"a\": [1, 2}\n", .json)
        XCTAssertFalse(missing.isEmpty)
        XCTAssertTrue(missing.contains { $0.message.contains("]") }, missing.map(\.message).joined(separator: " | "))
    }

    func testEveryErrorOfAFileIsFoundNotOnlyTheFirst() {
        let found = errors("{\n  \"a\": ,\n  \"b\": 2,\n  \"c\": ,\n  \"d\": 4\n}\n", .json)
        XCTAssertEqual(places(found), ["2:7", "4:7"])
    }

    func testAnErrorRunningOverSeveralLinesIsMarkedOnItsFirstOnly() {
        for error in errors("func f() {\n    let x = = =\n    more )) ((\n}\n", .swift) {
            XCTAssertEqual(error.start.line, error.end.line)
        }
    }

    func testNoMoreErrorsAreShownThanTheLimit() {
        let broken = "{\n" + (0..<400).map { "  \"k\($0)\": ,\n" }.joined() + "  \"end\": 1\n}\n"
        XCTAssertEqual(errors(broken, .json, expectErrors: true).count, SyntaxError.displayLimit)
        XCTAssertEqual(SyntaxError.displayLimit, 300)
    }

    func testSqlAndGroovyAreNeverAsked() {
        // Their grammars call valid MySQL procedures and Gradle scripts errors: better none than wrong ones.
        XCTAssertTrue(errors("select from where ((( ;;; garbage", .sql).isEmpty)
        XCTAssertTrue(errors("def x = {{{ ]]] )))", .groovy).isEmpty)
    }

    func testAPlainFileAndALightlyReadOneHaveNoErrors() {
        let lines = TextBuffer(string: "{ this is not json ]").lines
        for language in [Language.plain, .light(.json), .markdown] {
            let highlighter = Highlighter()
            highlighter.setLanguage(language, lines: lines)
            XCTAssertTrue(highlighter.errors(lines).isEmpty, "\(language)")
        }
    }
}
