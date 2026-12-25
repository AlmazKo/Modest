import XCTest
@testable import Modest

/// Markdown read into the blocks its page is made of.
final class MarkdownBlocksTests: XCTestCase {
    func testExcessivelyNestedQuotesFallBackToLiteralText() {
        var blocks = MarkdownParser.parse([String(repeating: "> ", count: 1000) + "Deep"])
        for _ in 0..<64 {
            guard case .quote(let nested, _)? = blocks.first else { return XCTFail("Missing quote") }
            blocks = nested
        }
        guard case .code(_, let lines, _)? = blocks.first else { return XCTFail("Missing fallback") }
        XCTAssertTrue(lines.first?.hasSuffix("Deep") == true)
    }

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
            .paragraph([t("look: "), MarkdownInline(text: "cat", picture: "c.png"), t(" there")], line: 0),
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

    func testAReferenceLinkTakesItsAddressFromItsDefinitionWhichIsNotOnThePage() {
        let text = "See [the guide][GUIDE], [Guide][], [guide] and [none].\n\n[Guide]: https://x.io/guide \"Title\"\n[logo]: <img/l o.png>"
        let link = MarkdownInline(text: "", link: "https://x.io/guide")
        func linked(_ s: String) -> MarkdownInline { var l = link; l.text = s; return l }
        XCTAssertEqual(parse(text), [.paragraph([t("See "), linked("the guide"), t(", "), linked("Guide"), t(", "), linked("guide"), t(" and [none].")], line: 0)])
        XCTAssertEqual(parse("![Logo][logo] and ![x][logo]\n\n[logo]: img/l.png"),
                       [.paragraph([MarkdownInline(text: "Logo", picture: "img/l.png"), t(" and "), MarkdownInline(text: "x", picture: "img/l.png")], line: 0)])
        XCTAssertEqual(parse("![Logo][logo]\n\n[logo]: img/l.png"), [.image(alt: "Logo", path: "img/l.png", line: 0)])
    }

    func testADefinitionCannotInterruptAParagraphNorStandInCode() {
        XCTAssertEqual(parse("text\n[a]: b"), [.paragraph([t("text [a]: b")], line: 0)])
        XCTAssertEqual(parse("```\n[a]: b\n```\n[a]"), [.code(language: "", lines: ["[a]: b"], line: 0), .paragraph([t("[a]")], line: 3)])
        XCTAssertEqual(parse("# Links\n[a]: https://a\n[b]: https://b\n\n[a] [b]"),
                       [.heading(level: 1, text: [t("Links")], line: 0), .paragraph([MarkdownInline(text: "a", link: "https://a"), t(" "), MarkdownInline(text: "b", link: "https://b")], line: 4)])
    }

    func testFootnotesAreNumberedAsTheyAreFirstReferredToAndStandAtTheFoot() {
        let text = "Two[^two] then one[^One] and two again[^two], and [^missing].\n\n[^one]: The first.\n[^two]: The second,\n    on two lines.\n\n    And a paragraph.\n\nAfter."
        let blocks = parse(text)
        XCTAssertEqual(blocks.count, 3)
        XCTAssertEqual(blocks[0], .paragraph([t("Two"), MarkdownInline(text: "1", link: "#fn-two", note: true), t(" then one"), MarkdownInline(text: "2", link: "#fn-one", note: true),
                                              t(" and two again"), MarkdownInline(text: "1", link: "#fn-two", note: true), t(", and [^missing].")], line: 0))
        XCTAssertEqual(blocks[1], .paragraph([t("After.")], line: 8))
        let back = { (label: String) in MarkdownInline(text: "\u{21A9}\u{FE0E}", link: "#fnref-" + label) }
        XCTAssertEqual(blocks[2], .footnotes([
            MarkdownFootnote(label: "two", blocks: [.paragraph([t("The second, on two lines.")], line: 3), .paragraph([t("And a paragraph."), t(" "), back("two")], line: 6)]),
            MarkdownFootnote(label: "one", blocks: [.paragraph([t("The first."), t(" "), back("one")], line: 2)]),
        ], line: 3))
        XCTAssertEqual(parse("[^a]: never referred to"), [])
    }

    func testAQuoteNamedByItsFirstLineIsGitHubsAlert() {
        XCTAssertEqual(parse("> [!NOTE]\n> Read **this**.\n\n> [!caution]\n> Careful"), [
            .alert(.note, [.paragraph([t("Read "), MarkdownInline(text: "this", bold: true), t(".")], line: 1)], line: 0),
            .alert(.caution, [.paragraph([t("Careful")], line: 4)], line: 3),
        ])
        XCTAssertEqual(parse("> [!NOTICE]\n> text"), [.quote([.paragraph([t("[!NOTICE] text")], line: 0)], line: 0)])
        XCTAssertEqual(parse("> [!TIP] text"), [.quote([.paragraph([t("[!TIP] text")], line: 0)], line: 0)])
        XCTAssertEqual(MarkdownAlert.important.title, "Important")
    }

    func testAPictureInALineIsItsOwnPieceAndKeepsTheLinkItIsTheTextOf() {
        XCTAssertEqual(MarkdownParser.inline("Build [![CI](ci.svg)](https://ci) ok"),
                       [t("Build "), MarkdownInline(text: "CI", link: "https://ci", picture: "ci.svg"), t(" ok")])
        XCTAssertEqual(MarkdownParser.inline("![a](1.png)![b](2.png)"), [MarkdownInline(text: "a", picture: "1.png"), MarkdownInline(text: "b", picture: "2.png")])
    }

    func testEveryNamedAndNumberedCharacterReference() {
        XCTAssertEqual(plain(MarkdownParser.inline("&rarr; &#8212; &#x1F600; &AElig; &CounterClockwiseContourIntegral; &copy;")), "→ — 😀 Æ ∳ ©")
        XCTAssertEqual(plain(MarkdownParser.inline("&bogus; &#; &#xZZ; & ;")), "&bogus; &#; &#xZZ; & ;")
        XCTAssertEqual(plain(MarkdownParser.inline("&#0; &#xD800;")), "\u{FFFD} \u{FFFD}")
        XCTAssertEqual(MarkdownParser.inline("`&amp;`"), [MarkdownInline(text: "&amp;", code: true)])
    }

    func testHTMLIsLeftAsWrittenWithItsTagsPartsMarked() {
        func tag(_ text: String, _ part: MarkdownTag) -> MarkdownInline { MarkdownInline(text: text, tag: part) }
        XCTAssertEqual(MarkdownParser.inline("Press <kbd>Ctrl</kbd> <img src=\"a_b.png\" width=40 /> <!-- c -->"), [
            t("Press "), tag("<kbd>", .name), t("Ctrl"), tag("</kbd>", .name), t(" "),
            tag("<img", .name), tag(" src=", .attribute), tag("\"a_b.png\"", .value), tag(" width=", .attribute), tag("40", .value), tag(" />", .name),
            t(" "), tag("<!-- c -->", .comment),
        ])
        XCTAssertEqual(MarkdownParser.inline("a < b > c, <3, <a href"), [t("a < b > c, <3, <a href")])
        XCTAssertEqual(MarkdownParser.inline("<details open>"), [tag("<details", .name), tag(" open", .attribute), tag(">", .name)])
    }

    func testFilesNamedAsAgentsNameThemAreLinksToBe() {
        func file(_ text: String, _ path: String, code: Bool = false, italic: Bool = false) -> MarkdownInline {
            MarkdownInline(text: text, italic: italic, code: code, link: path, file: true)
        }
        XCTAssertEqual(MarkdownParser.inline("See @AGENTS.md and @~/dotfiles/a.md, mail me@x.io, @alex, @types/node."), [
            t("See "), file("@AGENTS.md", "AGENTS.md"), t(" and "), file("@~/dotfiles/a.md", "~/dotfiles/a.md"),
            t(", mail me@x.io, @alex, "), file("@types/node", "types/node"), t("."),
        ])
        XCTAssertEqual(MarkdownParser.inline("Edit Sources/Page.swift:120:7, main.swift:42 and docs/spec/views.md. Not 10:30, e.g. or a/b."), [
            t("Edit "), file("Sources/Page.swift:120:7", "Sources/Page.swift:120:7"), t(", "), file("main.swift:42", "main.swift:42"),
            t(" and "), file("docs/spec/views.md", "docs/spec/views.md"), t(". Not 10:30, e.g. or a/b."),
        ])
        XCTAssertEqual(MarkdownParser.inline("`Page.swift:12` and `let x = 1` and `README` and `.gitignore`"), [
            file("Page.swift:12", "Page.swift:12", code: true), t(" and "), MarkdownInline(text: "let x = 1", code: true), t(" and "),
            MarkdownInline(text: "README", code: true), t(" and "), MarkdownInline(text: ".gitignore", code: true),
        ])
        XCTAssertEqual(MarkdownParser.inline("_a/b.md_ and ~~gone~~"), [file("a/b.md", "a/b.md", italic: true), t(" and "), MarkdownInline(text: "gone", strike: true)])
        XCTAssertEqual(MarkdownParser.inline("[@AGENTS.md](https://x)"), [MarkdownInline(text: "@AGENTS.md", link: "https://x")])   // a link's text is the link's
    }
}
