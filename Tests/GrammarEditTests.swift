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
        .objc: #"NSString *name = @"old";"#, .strings: #""name" = "old";"#,
        .http: "GET https://example.invalid/old", .nginx: "server_name old;",
        .graphql: #"query { user(name: "old") { id } }"#, .proto: #"syntax = "proto3"; import "old";"#,
        .wgsl: "fn main() { let old = 1u; }",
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

    func testAdditionalGrammarsColorRepresentativeTokens() throws {
        func check(_ code: CodeLanguage, _ source: String, _ tokens: [(String, Kind)]) throws {
            let lines = TextBuffer(string: source).lines
            let tree = try XCTUnwrap(SyntaxTree(language: code, lines: lines))
            let result = try colors(tree, lines).flatMap { $0 }
            let joined = source.replacingOccurrences(of: "\n", with: "") as NSString
            for (word, expected) in tokens {
                let span = try XCTUnwrap(Range(joined.range(of: word)))
                let actual = result[span].compactMap { Kind(rawValue: $0) }
                XCTAssertTrue(actual.allSatisfy { $0 == expected }, "\(code) \(word) \(actual)")
            }
        }
        try check(.objc, "@interface Example : NSObject\n@end\n", [("@interface", .keyword), ("@end", .keyword)])
        try check(.graphql, "query Lookup { user(id: 12) { name } }", [("query", .keyword), ("name", .key), ("12", .number)])
        try check(.proto, "syntax = \"proto3\"; message Note { string name = 1; }", [("message", .keyword), ("1", .number)])
        try check(.strings, "// note\n\"name\" = \"Hello\";", [("// note", .comment), ("name", .key), ("Hello", .string)])
        try check(.nginx, "server {\n listen 80;\n proxy_set_header Host $host;\n proxy_pass http://app;\n}\n",
                  [("server", .keyword), ("listen", .keyword), ("80", .number), ("$host", .key), ("http://app", .string)])
        try check(.wgsl, "@compute @workgroup_size(1) fn main() {}", [("compute", .meta), ("1", .number), ("fn", .keyword)])
    }

    func testHTTPUsesJSONForBothCompactAndIndentedBodies() throws {
        for body in ["{\"n\":42}", "{\n  \"n\": 42\n}"] {
            let lines = TextBuffer(string: "POST https://example.invalid\nContent-Type: application/json\n\n" + body + "\n###\nGET https://example.invalid\n").lines
            let highlighter = Highlighter()
            _ = try XCTUnwrap(QuerySet.get(.http))
            _ = try XCTUnwrap(QuerySet.get(.json))
            highlighter.setLanguage(.code(.http), lines: lines)
            var kinds = [UInt8]()
            highlighter.tokenize(0, lines, &kinds)
            XCTAssertEqual(kinds[0], Kind.function.rawValue)
            let row = body.contains("\n") ? 4 : 3
            highlighter.tokenize(row, lines, &kinds)
            let number = try XCTUnwrap(lines[row].firstIndex(of: 52))
            XCTAssertEqual(kinds[number], Kind.number.rawValue, body)
            highlighter.tokenize(lines.count - 2, lines, &kinds)
            XCTAssertEqual(kinds[0], Kind.function.rawValue)
        }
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
