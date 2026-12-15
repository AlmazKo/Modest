import XCTest
@testable import Modest

/// Markdown read into the blocks its page is made of.
final class MarkdownBlocksTests: XCTestCase {
    private func parse(_ text: String) -> [MarkdownBlock] { MarkdownParser.parse(text.components(separatedBy: "\n")) }
    private func plain(_ pieces: [MarkdownInline]) -> String { pieces.map(\.text).joined() }
    private func t(_ text: String) -> MarkdownInline { MarkdownInline(text: text) }

    func testHeadingsByTheirHashesAndByALineUnderThem() {
        XCTAssertEqual(parse("# One\n\n### Three ###\n\nTitle\n=====\n\nSub\n---"), [
            .heading(level: 1, text: [t("One")], line: 0),
            .heading(level: 3, text: [t("Three")], line: 2),
            .heading(level: 1, text: [t("Title")], line: 4),
            .heading(level: 2, text: [t("Sub")], line: 7),
        ])
        XCTAssertEqual(parse("#hashtag"), [.paragraph([t("#hashtag")], line: 0)])
    }

    func testAParagraphsLinesAreJoinedAndABlankLineEndsIt() {
        XCTAssertEqual(parse("one\ntwo\n\nthree"), [.paragraph([t("one two")], line: 0), .paragraph([t("three")], line: 3)])
        XCTAssertEqual(parse("one  \ntwo\\\nthree"), [.paragraph([t("one\ntwo\nthree")], line: 0)])   // two spaces or a backslash: a break kept
    }

    func testEmphasisCodeAndStrike() {
        XCTAssertEqual(MarkdownParser.inline("a **b** *c* `d` ~~e~~ ***f***"), [
            t("a "), MarkdownInline(text: "b", bold: true), t(" "), MarkdownInline(text: "c", italic: true), t(" "),
            MarkdownInline(text: "d", code: true), t(" "), MarkdownInline(text: "e", strike: true), t(" "),
            MarkdownInline(text: "f", bold: true, italic: true),
        ])
        XCTAssertEqual(MarkdownParser.inline("*a **b** c*"), [
            MarkdownInline(text: "a ", italic: true), MarkdownInline(text: "b", bold: true, italic: true), MarkdownInline(text: " c", italic: true),
        ])
    }

    func testMarkupThatOpensNothingIsText() {
        XCTAssertEqual(plain(MarkdownParser.inline("2 * 3 * 4")), "2 * 3 * 4")
        XCTAssertEqual(MarkdownParser.inline("snake_case_name"), [t("snake_case_name")])
        XCTAssertEqual(MarkdownParser.inline("\\*not\\* `a * b`"), [t("*not* "), MarkdownInline(text: "a * b", code: true)])
        XCTAssertEqual(plain(MarkdownParser.inline("a ` b")), "a ` b")
        XCTAssertEqual(MarkdownParser.inline("AT&amp;T &lt;x&gt;"), [t("AT&T <x>")])
    }

    func testLinksAndAddresses() {
        XCTAssertEqual(MarkdownParser.inline("see [the **docs**](docs/a.md \"title\") now"), [
            t("see "), MarkdownInline(text: "the ", link: "docs/a.md"), MarkdownInline(text: "docs", bold: true, link: "docs/a.md"), t(" now"),
        ])
        XCTAssertEqual(MarkdownParser.inline("at https://example.com/a, and <mailto:a@b.c>"), [
            t("at "), MarkdownInline(text: "https://example.com/a", link: "https://example.com/a"), t(", and "),
            MarkdownInline(text: "mailto:a@b.c", link: "mailto:a@b.c"),
        ])
        XCTAssertEqual(MarkdownParser.inline("[not a link] here"), [t("[not a link] here")])
    }

    func testAPictureAloneIsABlockAndAmongWordsItsAltText() {
        XCTAssertEqual(parse("![A cat](img/cat.png)"), [.image(alt: "A cat", path: "img/cat.png", line: 0)])
        XCTAssertEqual(parse("[![Badge](b.svg)](https://ci)"), [.image(alt: "Badge", path: "b.svg", line: 0)])
        XCTAssertEqual(parse("look: ![cat](c.png) there"), [
            .paragraph([t("look: "), MarkdownInline(text: "cat", link: "c.png", image: true), t(" there")], line: 0),
        ])
    }

    func testFencedCodeKeepsItsLinesAndItsLanguage() {
        XCTAssertEqual(parse("```swift\nlet a = 1\n\n  # not a heading\n```\nafter"), [
            .code(language: "swift", lines: ["let a = 1", "", "  # not a heading"], line: 0),
            .paragraph([t("after")], line: 5),
        ])
        XCTAssertEqual(parse("~~~\n```\n~~~"), [.code(language: "", lines: ["```"], line: 0)])
        XCTAssertEqual(parse("    indented\n    more"), [.code(language: "", lines: ["indented", "more"], line: 0)])
    }

    func testFrontMatterIsShownAsYaml() {
        XCTAssertEqual(parse("---\ntitle: A\n---\n# A"), [
            .code(language: "yaml", lines: ["title: A"], line: 0),
            .heading(level: 1, text: [t("A")], line: 3),
        ])
    }

    func testListsNestAndKeepTheirNumbers() {
        XCTAssertEqual(parse("- a\n- b\n  - c\n  - d\n- e"), [
            .list(ordered: false, start: 1, items: [
                MarkdownItem(blocks: [.paragraph([t("a")], line: 0)]),
                MarkdownItem(blocks: [.paragraph([t("b")], line: 1), .list(ordered: false, start: 1, items: [
                    MarkdownItem(blocks: [.paragraph([t("c")], line: 2)]),
                    MarkdownItem(blocks: [.paragraph([t("d")], line: 3)]),
                ], line: 2)]),
                MarkdownItem(blocks: [.paragraph([t("e")], line: 4)]),
            ], line: 0),
        ])
        guard case .list(true, 3, let items, 0)? = parse("3. three\n4. four").first else { return XCTFail() }
        XCTAssertEqual(items.count, 2)
    }

    func testAnItemHoldsParagraphsAndCodeIndentedUnderIt() {
        guard case .list(_, _, let items, _)? = parse("1. first\n\n   more of it\n\n   ```\n   code\n   ```\n2. second").first else { return XCTFail() }
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].blocks, [
            .paragraph([t("first")], line: 0), .paragraph([t("more of it")], line: 2), .code(language: "", lines: ["code"], line: 4),
        ])
    }

    func testTasksHaveBoxes() {
        guard case .list(_, _, let items, _)? = parse("- [ ] open\n- [x] done\n- plain").first else { return XCTFail() }
        XCTAssertEqual(items.map(\.task), [false, true, nil])
        XCTAssertEqual(items[1].blocks, [.paragraph([t("done")], line: 1)])
    }

    func testAListEndsAtAParagraphAndARuleIsNoItem() {
        XCTAssertEqual(parse("- a\n\ntext\n\n---\n* * *").count, 4)
        XCTAssertEqual(parse("---").first, .rule(line: 0))
    }

    func testQuotesHoldBlocks() {
        XCTAssertEqual(parse("> # Note\n> text\n> more\n\nout"), [
            .quote([.heading(level: 1, text: [t("Note")], line: 0), .paragraph([t("text more")], line: 1)], line: 0),
            .paragraph([t("out")], line: 4),
        ])
    }

    func testATableHasItsCellsAndTheirSides() {
        XCTAssertEqual(parse("| Name | Km |\n|:-----|---:|\n| **Eagle** | 12.4 |\n| a \\| b | `x|y` |\nafter"), [
            .table(header: [[t("Name")], [t("Km")]], alignment: [.left, .right], rows: [
                [[MarkdownInline(text: "Eagle", bold: true)], [t("12.4")]],
                [[t("a | b")], [MarkdownInline(text: "x|y", code: true)]],
            ], line: 0),
            .paragraph([t("after")], line: 4),
        ])
        XCTAssertEqual(parse("a | b\nnot a table").count, 1)
    }

    func testCommentsAreNotOnThePage() {
        XCTAssertEqual(parse("<!-- note\nmore -->\ntext"), [.paragraph([t("text")], line: 2)])
    }
}
