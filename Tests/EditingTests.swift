import XCTest
@testable import Modest

final class EditingTests: XCTestCase {
    func testRandomEditsAgainstFlatText() {
        for indexed in [false, true] {
            var seed: UInt64 = 12345
            func pick(_ count: Int) -> Int {
                seed = seed &* 6364136223846793005 &+ 1
                return Int((seed >> 32) % UInt64(count))
            }
            var reference = Array("one\n二\n🚀\n")
            let buffer = TextBuffer(data: Data("one\r\n二\r\n🚀\r\n".utf8), index: indexed)
            func position(_ offset: Int) -> Pos {
                let rows = reference.prefix(offset).split(separator: "\n", omittingEmptySubsequences: false)
                return Pos(rows.count - 1, String(rows.last!).utf16.count)
            }
            let inserts = ["", "ab", "\r\n", "\n\n", "🚀", "e\u{301}", "中\t\nend"]
            for step in 0..<500 {
                let start = pick(reference.count + 1)
                let end = start + pick(reference.count - start + 1)
                let insert = inserts[pick(inserts.count)]
                let change = buffer.replace(position(start), position(end), with: Array(insert.utf16))
                let context = "indexed=\(indexed), step=\(step)"
                XCTAssertEqual(change.removed, Array(String(reference[start..<end]).utf16), context)
                let normalized = insert.replacingOccurrences(of: "\r\n", with: "\n")
                reference.replaceSubrange(start..<end, with: normalized)
                XCTAssertEqual(change.end, position(start + normalized.count), context)
                XCTAssertEqual(buffer.marks.count, buffer.lines.count, context)
                let expected = String(reference).replacingOccurrences(of: "\n", with: "\r\n")
                guard buffer.data() == Data(expected.utf8) else { return XCTFail(context) }
            }
        }
    }

    func testBlockEditsPreserveSnapshotsAndMatchFullWrap() {
        for indexed in [false, true] {
            var seed: UInt64 = 9907
            func pick(_ n: Int) -> Int {
                seed = seed &* 6364136223846793005 &+ 1
                return Int(seed >> 32) % n
            }
            var reference = (0..<1536).map { Array("line \($0)".utf16) }
            let bytes = Data(reference.map { String(decoding: $0, as: UTF16.self) }.joined(separator: "\n").utf8)
            let buffer = TextBuffer(data: bytes, index: indexed)
            let original = buffer.lines
            let layout = WrapLayout(lines: original, cols: 7) { _ in nil }
            let samples = ["", "abc", "long word and another", "🚀\tB", "文中", "x\ty z"].map { Array($0.utf16) }
            for step in 0..<160 {
                let i = step == 0 ? 255 : pick(reference.count)
                let last = min(reference.count - 1, i + (step == 0 ? 540 : pick(6)))
                let count = step == 1 ? 1030 : 1 + pick(6)
                let replacement = (0..<count).map { _ in samples[pick(samples.count)] }
                let previous = buffer.lines
                let before = reference[i]
                let text = Array(replacement.joined(separator: [UInt16(10)]))
                let change = buffer.replace(Pos(i, 0), Pos(last, reference[last].count), with: text)
                reference.replaceSubrange(i...last, with: replacement)
                layout.replace(i...last, through: change.end.line, lines: buffer.lines)
                XCTAssertEqual(previous[i], before)
                XCTAssertTrue(buffer.lines.elementsEqual(reference))
                let fresh = WrapLayout(lines: buffer.lines, cols: 7) { _ in nil }
                XCTAssertEqual(layout.totalRows, fresh.totalRows)
                for line in [0, i, change.end.line, pick(reference.count), reference.count - 1] {
                    XCTAssertEqual(layout.starts(line), fresh.starts(line))
                    XCTAssertEqual(layout.rowTop(line), fresh.rowTop(line))
                    XCTAssertEqual(layout.rows(line), fresh.rows(line))
                    let sub = fresh.rows(line) - 1
                    let pos = layout.lineAt(row: fresh.rowTop(line) + sub)
                    XCTAssertEqual(pos.line, line)
                    XCTAssertEqual(pos.sub, sub)
                }
            }
            XCTAssertEqual(original[255], Array("line 255".utf16))
            XCTAssertEqual(buffer.data(), TextBuffer(string: reference.map { String(decoding: $0, as: UTF16.self) }.joined(separator: "\n")).data())
        }
    }

    func testWrapSkipsEntireHiddenBlocksAndUpdatesPrefixSums() {
        let buffer = TextBuffer(string: String(repeating: "abc\n", count: 1024))
        let hidden = buffer.lines.indices.map { (1...800).contains($0) }
        let layout = WrapLayout(lines: buffer.lines, cols: 4, hidden: hidden) { _ in nil }
        XCTAssertEqual(layout.lineAt(row: 1).line, 801)
        for i in [0, 801, 1024] {
            layout.relayout(i, Array("abcdefghij".utf16), map: nil)
            XCTAssertEqual(layout.rows(i), 3)
        }
        XCTAssertEqual(layout.lineAt(row: 3).line, 801)
        XCTAssertEqual(layout.rowTop(1024), 228)
        XCTAssertEqual(layout.totalRows, 231)
        let change = buffer.replace(Pos(0, 0), Pos(0, 3), with: [97, 10, 98])
        layout.replace(0...0, through: change.end.line, lines: buffer.lines)
        XCTAssertEqual(layout.lineAt(row: 2).line, 802)
        XCTAssertEqual(layout.rows(802), 3)
    }

    func testRepeatedSplitsAndJoinsAtStartKeepWrappedTail() {
        let buffer = TextBuffer(string: "abcdefghij")
        let layout = WrapLayout(lines: buffer.lines, cols: 4) { _ in nil }
        for i in 1...1500 {
            _ = buffer.replace(Pos(0, 0), Pos(0, 0), with: [10])
            layout.replace(0...0, through: 1, lines: buffer.lines)
            XCTAssertEqual(layout.lineAt(row: i + 2).line, i)
        }
        for i in (0..<1500).reversed() {
            _ = buffer.replace(Pos(0, 0), Pos(1, 0), with: [])
            layout.replace(0...1, through: 0, lines: buffer.lines)
            XCTAssertEqual(layout.rowTop(i), i)
            XCTAssertEqual(layout.totalRows, i + 3)
        }
        XCTAssertEqual(layout.starts(0), [0, 4, 8])
        XCTAssertEqual(buffer.data(), Data("abcdefghij".utf8))
    }

    func testReflowMovesOnlyFollowingVisibleRows() {
        let lines = TextBuffer(string: "ab cd ef\nhidden\nab🚀x\n").lines
        let layout = WrapLayout(lines: lines, cols: 4, hidden: [false, true, false, false]) { _ in nil }
        XCTAssertEqual(layout.starts(0), [0, 3, 6])
        XCTAssertEqual(layout.starts(2), [0, 4])
        XCTAssertEqual((0...lines.count).map(layout.rowTop), [0, 3, 3, 5, 6])
        layout.relayout(1, lines[1], map: nil)
        layout.relayout(0, lines[0], map: [0, 0, 0, 0, 0, 1, 2, 3, 4])
        XCTAssertNil(layout.starts(0))
        XCTAssertEqual((0...lines.count).map(layout.rowTop), [0, 1, 1, 3, 4])
        layout.relayout(0, lines[0], map: nil)
        XCTAssertEqual(layout.totalRows, 6)
    }

    func testCommitDiffNumbersFollowHunksAndSkipMissingNewlineMarkers() {
        let lines = TextBuffer(string: """
        diff --git a/file b/file
        --- a/file
        +++ b/file
        @@ -9,2 +9,2 @@ section
         same
        -old
        +new
        @@ -10004 +10004 @@
        -before
        \\ No newline at end of file
        +after
        """).lines
        let patch = CommitDiff(lines: lines)
        XCTAssertEqual(patch.rows.map(\.old), [9, 10, 0, 10004, 0])
        XCTAssertEqual(patch.rows.map(\.new), [9, 0, 10, 0, 10004])
        XCTAssertEqual(patch.digits, 5)
        XCTAssertEqual(patch.rows.count, patch.lines.count)
        XCTAssertNotEqual(patch.rows[1].tint, patch.rows[2].tint)
        XCTAssertEqual(patch.rows.map(\.breakBefore), [false, false, false, true, false])
        XCTAssertEqual(patch.lines, TextBuffer(string: "same\nold\nnew\nbefore\nafter").lines)
    }

    @MainActor func testCommitDiffHighlightsBothSourceRevisions() async throws {
        let old = "/* opened before the hunk\nold comment\n*/\nlet value = 7\n"
        let new = "struct Example {\nlet message = \"text\"\nlet value = 7\n}\n"
        var patch = CommitDiff(lines: TextBuffer(string: """
        @@ -2,3 +2,2 @@
        -old comment
        -*/
        +let message = "text"
         let value = 7
        """).lines)
        patch.prepareSyntax(path: "Example.swift", previous: nil) { Data(($0 ? old : new).utf8) }
        let view = EditorView()
        view.showPatch(patch)
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline && (view.kinds(ofLine: 0)[0] == 0 || view.kinds(ofLine: 2)[0] == 0) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(view.kinds(ofLine: 0)[0], Kind.comment.rawValue)
        XCTAssertEqual(view.kinds(ofLine: 2)[0], Kind.keyword.rawValue)
        XCTAssertEqual(view.kinds(ofLine: 2)[15], Kind.string.rawValue)
        XCTAssertEqual(view.kinds(ofLine: 3).last, Kind.number.rawValue)
        XCTAssertEqual(view.buffer.lines, patch.lines)
    }

    @MainActor func testCommitDiffOmitsGitMarkupAndKeepsSourceColumns() {
        var patch = CommitDiff(lines: TextBuffer(string: "@@ -41 +72 @@\n-\t-12\n+\t123\n").lines)
        patch.prepareSyntax(path: "events.jsonl", previous: nil) { _ in nil }
        let view = EditorView()
        view.showPatch(patch)
        view.selectAll(nil)
        XCTAssertEqual(view.copiedText, "\t-12\n\t123")
        for i in 0...1 {
            XCTAssertEqual(view.buffer.visualCol(Pos(i, 1)), tabWidth)
            XCTAssertEqual(view.kinds(ofLine: i)[0], Kind.plain.rawValue)
            XCTAssertEqual(view.kinds(ofLine: i).last, Kind.number.rawValue)
        }
        let wrap = WrapLayout(lines: patch.lines, cols: tabWidth + 3) { _ in nil }
        XCTAssertEqual(wrap.rows(1), 1)
        view.showPatch(CommitDiff(lines: TextBuffer(string: "@@ -1,2 +1,3 @@\n---i\n+++i\n @@ code\n+\n").lines))
        view.selectAll(nil)
        XCTAssertEqual(view.copiedText, "--i\n++i\n@@ code\n")
    }

    func testCommitDiffDetectsRenamedLanguagesAndSkipsMissingSides() {
        var patch = CommitDiff(lines: TextBuffer(string: "@@ -1 +1 @@\n-def a = 1\n+let a = 1").lines)
        patch.prepareSyntax(path: "Example.swift", previous: "Example.groovy") { _ in nil }
        XCTAssertEqual(patch.before?.language, .code(.groovy))
        XCTAssertEqual(patch.after?.language, .code(.swift))
        var deleted = CommitDiff(lines: TextBuffer(string: "@@ -1 +0,0 @@\n-let a = 1").lines)
        deleted.prepareSyntax(path: "a.swift", previous: nil) { old in
            XCTAssertTrue(old)
            return nil
        }
        XCTAssertNotNil(deleted.before)
        XCTAssertNil(deleted.after)
    }

    func testDiffTracksDeletionAtBothEdgesAndInsertionBetweenRepeatedLines() {
        let old = TextBuffer(string: "gone\na\nb\na\nz\ngone").lines
        let new = TextBuffer(string: "a\nb\nextra\na\nz").lines
        XCTAssertEqual(LineDiff.marks(old: old, new: new), [4, 0, 2, 0, 8])
        let hunks = LineDiff.hunks(old: old, new: new)
        XCTAssertEqual((0..<6).map { LineDiff.follow($0, hunks) }, [0, 0, 1, 3, 4, 5])
        XCTAssertEqual(LineDiff.marks(old: new, new: old), [2, 0, 0, 4, 0, 2])
    }

    func testMarkdownLinksRespectCodeAndResolveReferencesAndAnchors() {
        let lines = TextBuffer(string: """
        [see][guide] and `[ignored](x)`
        [guide]: <a b.md> "Title"
        ## Section Two
        [next](docs/a(b).md)
        """).lines
        XCTAssertEqual(MarkdownLink.find(in: lines, at: Pos(0, 2))?.to, "a b.md")
        XCTAssertNil(MarkdownLink.find(in: lines, at: Pos(0, 21)))
        XCTAssertEqual(MarkdownLink.find(in: lines, at: Pos(3, 2))?.to, "docs/a(b).md")
        let file = URL(fileURLWithPath: "/notes.md")
        func resolve(_ link: String) -> Navigation.Result? {
            Navigation.markdown(link, in: lines, file: file, folder: nil)
        }
        XCTAssertEqual(resolve("#section-two")?.targets, [.init(url: file, line: 2)])
        XCTAssertNil(resolve("#missing"))
        XCTAssertNil(resolve("mailto:test@example.org"))
        XCTAssertEqual(resolve("https://example.org")?.web?.host, "example.org")
    }
}

extension EditingTests {
    func testSuspendedBufferPreservesNarrowWideAndEmptyLines() {
        let data = Data(String(repeating: "abcé\r\n\r\n中文🚀\r\n", count: 5000).utf8)
        let buffer = TextBuffer(data: data)
        buffer.suspend()
        buffer.suspend()
        XCTAssertEqual(buffer.data(), data)
        XCTAssertEqual(buffer.lines.count, 15001)
    }

    func testColorLiteralsKeepChannelOrderAndAlphaSyntax() throws {
        let cases: [(CodeLanguage, String, String)] = [
            (.css, "#FF000080", "#FF000080"),
            (.xml, "#80FF0000", "#80FF0000"),
            (.css, "rgba(255, 0, 0, 50%)", "rgba(255, 0, 0, 0.5)"),
            (.kotlin, "Color(0x80FF0000)", "80FF0000"),
            (.swift, "red: 255/255, green: 0, blue: 0, opacity: 0.5",
             "red: 1.0, green: 0.0, blue: 0.0, opacity: 0.5")
        ]
        for (language, literal, expected) in cases {
            let value = try XCTUnwrap(ColorLiteral.find(in: Array(literal.utf16), language))
            XCTAssertEqual(value.packed, 0x800000FF)
            XCTAssertEqual(ColorLiteral.text(value.form, red: 1, green: 0, blue: 0, alpha: 0.5), expected)
        }
        XCTAssertNil(ColorLiteral.find(in: Array("#abc".utf16), .python))
        let short = try XCTUnwrap(ColorLiteral.find(in: Array("'#abc'".utf16), .python))
        XCTAssertEqual(ColorLiteral.text(short.form, red: 1, green: 0, blue: 1, alpha: 1), "#f0f")
    }

    @MainActor func testPartialJSONHighlightingHandlesEscapesAndComments() {
        let lines = TextBuffer(string: #"{"a":"\u1234","b":-2.1e+3,"c":true} // tail"#).lines
        let highlighter = Highlighter()
        highlighter.setLanguage(.code(.json), lines: lines, partial: true)
        var kinds = [UInt8]()
        _ = highlighter.tokenize(0, lines, &kinds)
        XCTAssertEqual(kinds[2], Kind.key.rawValue)
        XCTAssertEqual(kinds[6], Kind.keyword.rawValue)
        XCTAssertEqual(kinds[18], Kind.number.rawValue)
        XCTAssertEqual(kinds[lines[0].count - 1], Kind.comment.rawValue)
        XCTAssertTrue(highlighter.isInert(at: Pos(0, 8), lines))
        XCTAssertFalse(highlighter.isInert(at: Pos(0, 18), lines))
    }
}
