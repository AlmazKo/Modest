import XCTest
@testable import Modest

final class SearchTests: XCTestCase {
    // Exercise both the native UTF-16 and indexed UTF-8 paths, even for tiny fixtures.
    private func check(_ input: String, _ query: SearchQuery, _ expected: [Match],
                       from: Pos = Pos(0, 0), to: Pos? = nil,
                       file: StaticString = #filePath, line: UInt = #line) {
        for indexed in [false, true] {
            let buffer = TextBuffer(data: Data(input.utf8), index: indexed)
            XCTAssertEqual(buffer.lines.indexed, indexed, file: file, line: line)
            let hits = Searcher(query).search(buffer.lines, from: from, to: to ?? buffer.end)
            XCTAssertEqual(hits, expected, "indexed = \(indexed)", file: file, line: line)
        }
    }

    private func hit(_ start: Int, _ end: Int, line: Int = 0) -> Match {
        Match(line: line, start: start, end: end)
    }

    func testLiteralCaseAndNonOverlappingMatches() {
        check("AaAaA", SearchQuery(text: "aa"), [hit(0, 2), hit(2, 4)])
        check("Foo foo", SearchQuery(text: "foo", matchCase: true), [hit(4, 7)])
        check("a.b axb", SearchQuery(text: "a.b"), [hit(0, 3)])
    }

    func testUTF16OffsetsAndCaseFolding() {
        check("😃 Ёж ёж", SearchQuery(text: "ёж"), [hit(3, 5), hit(6, 8)])
        check("😃 雪 Foo foo", SearchQuery(text: "foo"), [hit(5, 8), hit(9, 12)])
        check("KkK", SearchQuery(text: "k"), [hit(0, 1), hit(1, 2), hit(2, 3)])
    }

    func testByteScanAcrossVectorBoundaries() {
        for n in 0...33 {
            let padding = String(repeating: ".", count: n)
            check(padding + "Foo" + padding + "foo", SearchQuery(text: "foo"),
                  [hit(n, n + 3), hit(2 * n + 3, 2 * n + 6)])
        }
    }

    func testMultilineScopeWithCRLF() {
        check("aa aa\r\n\r\naa\r\naa aa", SearchQuery(text: "aa"),
              [hit(3, 5), hit(0, 2, line: 2), hit(0, 2, line: 3)],
              from: Pos(0, 1), to: Pos(3, 4))
    }

    func testWholeWords() {
        check("foo foobar foo_ foo. 1foo", SearchQuery(text: "foo", words: true), [hit(0, 3), hit(16, 19)])
    }

    func testWholeWordsOverlapAfterRejectedBoundary() {
        check("x---", SearchQuery(text: "--", words: true), [hit(2, 4)])
        check("k K K\nK_k K", SearchQuery(text: "k", words: true),
              [hit(0, 1), hit(2, 3), hit(4, 5), hit(4, 5, line: 1)])
    }

    func testWholeWordsAcrossVectorBoundariesAndEditedRows() {
        let query = SearchQuery(text: "foo", words: true)
        for n in 0...33 {
            let padding = String(repeating: ".", count: n)
            check(padding + "xFoo Foo FOO_ foo", query, [hit(n + 5, n + 8), hit(n + 14, n + 17)])
        }
        let buffer = TextBuffer(data: Data("foo\nfoo\nfoo".utf8), index: true)
        _ = buffer.replace(Pos(1, 0), Pos(1, 0), with: Array("x".utf16))
        XCTAssertEqual(Searcher(query).search(buffer.lines, from: Pos(0, 0), to: buffer.end),
                       [hit(0, 3), hit(0, 3, line: 2)])
    }

    func testWholeWordsBesideUnicodePunctuation() {
        check("«слово» —слово…", SearchQuery(text: "слово", words: true), [hit(1, 6), hit(9, 14)])
    }

    func testWholeWordsDistinguishEmojiFromLettersAndMarks() {
        let query = SearchQuery(text: "foo", words: true)
        check("😃foo😃", query, [hit(2, 5)])
        check("𐐀foo foo𐐀 foo\u{301} яfoo foo١", query, [])
        check("foo\u{A0}foo", query, [hit(0, 3), hit(4, 7)])
    }

    func testInvalidRegex() {
        let query = SearchQuery(text: "(", regex: true)
        XCTAssertFalse(Searcher(query).isValid)
        check("abc", query, [])
    }

    func testEmptyAndZeroLengthMatches() {
        check("abc", SearchQuery(), [])
        check("abc", SearchQuery(text: "(?=b)", regex: true), [])
    }

    func testCancelledSearch() {
        let buffer = TextBuffer(string: "abc")
        let progress = Progress(totalUnitCount: 1)
        progress.cancel()
        XCTAssertTrue(Searcher(SearchQuery(text: "a")).search(buffer.lines, from: Pos(0, 0),
                                                              to: buffer.end, progress: progress).isEmpty)
    }
}
