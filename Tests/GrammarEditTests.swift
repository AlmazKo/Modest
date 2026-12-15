import XCTest
@testable import Modest

@MainActor
final class GrammarEditTests: XCTestCase {
    // All fixtures contain one editable marker. Exercise the cached colours before the edit.
    private let samples: [CodeLanguage: String] = [
        .json: #"{"name":"old"}"#, .yaml: "name: old", .toml: "name = \"old\"",
        .swift: "let name = \"old\"", .kotlin: "val name = \"old\"",
        .java: "class A { String name = \"old\"; }", .python: "name = 'old'",
        .javascript: "const name = 'old';", .typescript: "const name: string = 'old';",
        .tsx: "const el = <div>old</div>;", .go: "package main\nvar name = \"old\"",
        .rust: "fn main() { let name = \"old\"; }", .bash: "echo 'old'",
        .html: "<div>old</div>", .css: ".a { content: 'old'; }", .scss: "$name: 'old';",
        .dockerfile: "FROM alpine\nRUN echo old", .xml: "<name>old</name>",
        .ini: "[section]\nname=old", .properties: "name=old", .make: "NAME := old",
        .diff: "--- a/x\n+++ b/x\n@@ -1 +1 @@\n-old\n+new", .lua: "local name = 'old'",
        .c: "char *name = \"old\";", .cpp: "auto name = \"old\";", .ruby: "name = 'old'",
        .csharp: #"class A { string name = "old"; }"#, .php: "<?php $name = 'old';",
        .scala: #"object A { val name = "old" }"#, .r: "name <- 'old'", .hcl: #"name = "old""#,
        .groovy: "def name = 'old'", .sql: "SELECT 'old';",
    ]

    private func colors(_ tree: SyntaxTree, _ lines: TextLines) throws -> [[UInt8]] {
        if tree.kinds(0, lines) == nil {
            let ready = expectation(description: "Initial parse")
            tree.onParsed = { ready.fulfill() }
            wait(for: [ready], timeout: 3)
            tree.onParsed = nil
        }
        return try lines.indices.map { try XCTUnwrap(tree.kinds($0, lines)) }
    }

    func testRapidEditsDuringInitialJSONParsePublishLatestHighlighting() throws {
        let input = "[0,\n" + String(repeating: "{\"value\":123},\n", count: 12_000) + "0]"
        let buffer = TextBuffer(string: input)
        let tree = try XCTUnwrap(SyntaxTree(language: .json, lines: buffer.lines))
        let start = Pos(0, 1)
        var end = Pos(0, 2)
        for value in ["true", "42", "false", "null", "\"latest\""] {
            tree.willEdit(at: start, lines: buffer.lines)
            let edit = buffer.replace(start, end, with: Array(value.utf16))
            tree.edit(start: start, oldEnd: end, removed: edit.removed.count,
                      inserted: value.utf16.count, newEnd: edit.end, lines: buffer.lines)
            end = edit.end
        }
        let expected = TextBuffer(string: "[\"latest\",\n0]")
        let fresh = try XCTUnwrap(SyntaxTree(language: .json, lines: expected.lines))
        let first = try colors(fresh, expected.lines)[0]
        if tree.kinds(0, buffer.lines) == nil {
            let ready = expectation(description: "Latest parse published")
            tree.onParsed = {
                if tree.kinds(0, buffer.lines) != nil { ready.fulfill() }
            }
            wait(for: [ready], timeout: 10)
            tree.onParsed = nil
        }
        XCTAssertEqual(tree.kinds(0, buffer.lines), first)
    }

    func testIncrementalHighlightingMatchesFreshParseAfterEditAndRevert() throws {
        for language in CodeLanguage.allCases {
            let input = try XCTUnwrap(samples[language], language.rawValue) + "\n"
            let buffer = TextBuffer(string: input)
            let tree = try XCTUnwrap(SyntaxTree(language: language, lines: buffer.lines), language.rawValue)
            let original = try colors(tree, buffer.lines)
            let hit = try XCTUnwrap(Searcher(SearchQuery(text: "old")).search(buffer.lines, from: Pos(0, 0), to: buffer.end).first)
            let checksLiteral = [CodeLanguage.csharp, .scala, .php, .r, .hcl].contains(language)
            if checksLiteral {
                XCTAssertEqual(original[hit.line][hit.start], Kind.string.rawValue, language.rawValue)
            }
            let start = Pos(hit.line, hit.start)
            var end = Pos(hit.line, hit.end)
            for value in ["大雪🚀", "old"] {
                let units = Array(value.utf16)
                tree.willEdit(at: start, lines: buffer.lines)
                let edit = buffer.replace(start, end, with: units)
                tree.edit(start: start, oldEnd: end, removed: edit.removed.count, inserted: units.count,
                          newEnd: edit.end, lines: buffer.lines)
                end = edit.end
                let expected = input.replacingOccurrences(of: "old", with: value)
                XCTAssertEqual(buffer.data(), Data(expected.utf8), language.rawValue)
                if checksLiteral {
                    let updated = try colors(tree, buffer.lines)
                    XCTAssertEqual(updated[start.line][start.col], Kind.string.rawValue, language.rawValue)
                }
                let fresh = try XCTUnwrap(SyntaxTree(language: language, lines: buffer.lines))
                XCTAssertEqual(try colors(tree, buffer.lines), try colors(fresh, buffer.lines), language.rawValue)
            }
            XCTAssertEqual(try colors(tree, buffer.lines), original, language.rawValue)
        }
    }
}
