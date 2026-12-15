import XCTest
@testable import Modest

final class MarkupLightTests: XCTestCase {
    private func colors(_ index: MarkupLight, _ lines: TextLines, _ i: Int) -> [UInt8] {
        let text = lines[i]
        var result = [UInt8](repeating: 0, count: max(1, text.count))
        result.withUnsafeMutableBufferPointer {
            index.color(i, text, lines, validThrough: lines.count, into: $0.baseAddress!)
        }
        return result
    }

    func testModeSelectionAndIndexing() {
        for ext in ["xml", "svg", "plist", "xsd", "rss", "html", "htm", "xhtml"] {
            let code: CodeLanguage = ["html", "htm", "xhtml"].contains(ext) ? .html : .xml
            let url = URL(fileURLWithPath: "/sample." + ext)
            XCTAssertEqual(Language(url: url, bytes: MarkupLight.threshold - 1), .code(code))
            for size in [MarkupLight.threshold, DocumentFile.plainSize, DocumentFile.jsonSize] {
                let mode = Language(url: url, bytes: size)
                XCTAssertEqual(mode, .light(code))
                XCTAssertTrue(DocumentFile.shouldIndex(bytes: size, language: mode))
            }
        }
        let xml = TextBuffer(string: "<root/>").lines
        XCTAssertEqual(Language(url: nil, lines: xml, bytes: DocumentFile.plainSize), .light(.xml))
    }

    func testXMLMultilineStateAndFolding() throws {
        let source = """
        <?xml version="1.0"?>
        <!DOCTYPE doc [<!ENTITY test "a>b">]>
        <doc
          id="1>
        2" xml:lang='fr'>
        <!-- <fake>
        </fake> -->
        <![CDATA[
        <x attr="y"/>
        ]]>
        <é:子>🚀 &amp;
        </é:子>
        <empty />
        </doc>
        """
        for indexed in [true, false] {
            let lines = TextBuffer(data: Data(source.utf8), index: indexed).lines
            let index = try XCTUnwrap(MarkupLight(html: false).updated(lines, from: 0, through: .max))
            XCTAssertEqual(index.folds, [2: 13, 5: 6, 7: 9, 10: 11])
            XCTAssertEqual(colors(index, lines, 0).first, Kind.meta.rawValue)
            XCTAssertEqual(colors(index, lines, 1).last, Kind.meta.rawValue)
            XCTAssertEqual(colors(index, lines, 2)[1], Kind.keyword.rawValue)
            XCTAssertEqual(colors(index, lines, 3)[2], Kind.meta.rawValue)
            XCTAssertEqual(colors(index, lines, 4)[0], Kind.string.rawValue)
            XCTAssertEqual(colors(index, lines, 6)[0], Kind.comment.rawValue)
            XCTAssertEqual(colors(index, lines, 8)[0], Kind.string.rawValue)
            XCTAssertEqual(colors(index, lines, 10).last, Kind.constant.rawValue)
        }
    }

    func testHTMLVoidTagsRawTextAndUnquotedAttributes() throws {
        let lines = TextBuffer(string: """
        <MAIN>
        <img src=a.png><br>
        <SCRIPT type="module">
        if (x < y) s = "<div>";
        </script>
        <style>
        /* <fake> */
        </STYLE>
        </main>
        """).lines
        let index = try XCTUnwrap(MarkupLight(html: true).updated(lines, from: 0, through: .max))
        XCTAssertEqual(index.folds, [0: 8, 2: 4, 5: 7])
        XCTAssertEqual(colors(index, lines, 1)[9], Kind.string.rawValue)
        for i in [3, 6] { XCTAssertTrue(colors(index, lines, i).allSatisfy { $0 == 0 }) }
    }

    func testEditsPropagateUntilBlockStateConverges() throws {
        let data = Data(("<root>\n" + String(repeating: "<x/>\n", count: 800) + "</root>").utf8)
        let buffer = TextBuffer(data: data, index: true)
        var index = try XCTUnwrap(MarkupLight(html: false).updated(buffer.lines, from: 0, through: .max))
        for (i, text) in [(255, "<!--"), (540, "-->"), (255, "<a/>"), (512, "<b>\n</b>")] {
            let end = buffer.replace(Pos(i, 0), Pos(i, buffer.lines.length(i)), with: Array(text.utf16)).end
            let lines = buffer.lines
            index = try XCTUnwrap(index.updated(lines, from: i, through: end.line == i ? i : .max))
            let fresh = try XCTUnwrap(MarkupLight(html: false).updated(lines, from: 0, through: .max))
            XCTAssertEqual(index.folds, fresh.folds)
            for line in [254, 255, 256, 511, 512, 539, 540, 541, 800] {
                XCTAssertEqual(colors(index, lines, line), colors(fresh, lines, line))
            }
        }
    }

    @MainActor func testRapidEditsPublishOnlyLatestIndex() {
        let buffer = TextBuffer(string: "<root>\n" + String(repeating: "<x/>\n", count: 1000) + "</root>")
        let highlighter = Highlighter()
        highlighter.setLanguage(.light(.xml), lines: buffer.lines)
        let ready = expectation(description: "Final markup state")
        highlighter.onChange = { ready.fulfill() }
        for (i, text) in [(1, "<!--"), (950, "-->"), (1, "<!-- edit")] {
            let a = Pos(i, 0), b = Pos(i, buffer.lines.length(i))
            highlighter.willEdit(at: a, lines: buffer.lines)
            let change = buffer.replace(a, b, with: Array(text.utf16))
            highlighter.edited(start: a, oldEnd: b, removed: change.removed.count, newEnd: change.end, lines: buffer.lines)
        }
        wait(for: [ready], timeout: 5)
        highlighter.onChange = nil
        XCTAssertEqual(highlighter.lightFold(0), 1001)
        XCTAssertEqual(highlighter.lightFold(1), 950)
        XCTAssertTrue(highlighter.isInert(at: Pos(900, 1), buffer.lines))
        XCTAssertFalse(highlighter.isInert(at: Pos(951, 1), buffer.lines))
        highlighter.suspend()
        XCTAssertFalse(highlighter.hasLightIndex)
    }

    func testMalformedAndClippedLinesDoNotCarryFalseFolds() throws {
        let data = Data(("<root>\n" + String(repeating: "<x>", count: 9000) + "\n</root>\n<ok>\n</ok>").utf8)
        let lines = TextBuffer(data: data, index: true).lines
        let index = try XCTUnwrap(MarkupLight(html: false).updated(lines, from: 0, through: .max))
        XCTAssertNil(index.folds[0])
        let prefix = lines.display(1, columns: 17)
        var clipped = [UInt8](repeating: 0, count: prefix.count)
        clipped.withUnsafeMutableBufferPointer {
            index.color(1, prefix, lines, validThrough: lines.count, into: $0.baseAddress!)
        }
        XCTAssertEqual(clipped, Array(colors(index, lines, 1).prefix(17)))
    }
}
