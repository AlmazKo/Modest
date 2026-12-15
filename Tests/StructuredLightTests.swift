import XCTest
@testable import Modest

final class StructuredLightTests: XCTestCase {
    func testJSONInlineAndMultilinePairsUseUTF16Positions() throws {
        let source = #"""
        [
        {"🚀":[1,"\"]"]}, /* }
        ] */ {
        "x": [] // }
        }
        ]
        """#
        for indexed in [true, false] {
            let lines = TextBuffer(data: Data(source.utf8), index: indexed).lines
            let index = try XCTUnwrap(StructuredLight(yaml: false).updated(lines, from: 0, through: .max))
            XCTAssertEqual(index.fold(0), 5)
            XCTAssertNil(index.fold(1))
            XCTAssertTrue(index.inComment(2))
            XCTAssertEqual(index.fold(2), 4)
            let pairs = index.pairs(at: Pos(1, 7), lines: lines)
            XCTAssertEqual(pairs.map { $0.0 }, [Pos(1, 6), Pos(1, 0), Pos(0, 0)])
            XCTAssertEqual(pairs.map { $0.1 }, [Pos(1, 14), Pos(1, 15), Pos(5, 0)])
            XCTAssertEqual(index.pairs(at: Pos(3, 5), lines: lines).map { $0.0 },
                           [Pos(3, 5), Pos(2, 5), Pos(0, 0)])
        }
    }

    func testJSONMalformedAndDeepInput() throws {
        let lines = TextBuffer(string: "{\n]\n" + String(repeating: "[", count: 20000)
                               + String(repeating: "]", count: 20000)).lines
        let index = try XCTUnwrap(StructuredLight(yaml: false).updated(lines, from: 0, through: .max))
        XCTAssertNil(index.fold(0))
        XCTAssertTrue(index.pairs(at: Pos(2, 19999), lines: lines).isEmpty)
    }

    @MainActor func testJSONLatestEditAcrossBlocks() {
        let buffer = TextBuffer(string: "[\n" + String(repeating: "{}\n", count: 800) + "]")
        let highlighter = Highlighter()
        let ready = expectation(description: "Latest index")
        highlighter.setLanguage(.light(.json), lines: buffer.lines)
        highlighter.onChange = { ready.fulfill() }
        for (i, text) in [(255, "/*"), (520, "*/"), (255, "/* [")] {
            let a = Pos(i, 0), b = Pos(i, buffer.lines.length(i))
            highlighter.willEdit(at: a, lines: buffer.lines)
            let change = buffer.replace(a, b, with: Array(text.utf16))
            highlighter.edited(start: a, oldEnd: b, removed: change.removed.count, newEnd: change.end, lines: buffer.lines)
        }
        wait(for: [ready], timeout: 5)
        XCTAssertNil(highlighter.bracketPair(at: Pos(512, 0), buffer.lines))
        XCTAssertTrue(highlighter.isInert(at: Pos(512, 0), buffer.lines))
        XCTAssertEqual(highlighter.bracketPair(at: Pos(521, 0), buffer.lines)?.1, Pos(521, 1))
        XCTAssertEqual(highlighter.brackets(around: Pos(512, 1), buffer.lines)?.1, Pos(801, 0))
        XCTAssertEqual(highlighter.ranges(enclosing: Pos(521, 0), Pos(522, 0), buffer.lines).map { $0.1 }, [Pos(801, 1)])
    }

    func testYAMLBlockScalarsQuotesAndIndentationAfterEdit() throws {
        let source = "root:\n  text: |-\n" + String(repeating: "    # literal\n", count: 520)
            + "  list: [true, 42]\n  key: 'a''b\n  # still quoted'\n# skip\n\ntail: null"
        let buffer = TextBuffer(data: Data(source.utf8), index: true)
        var index = try XCTUnwrap(StructuredLight(yaml: true).updated(buffer.lines, from: 0, through: .max))
        func color(_ i: Int, _ col: Int) -> Kind? {
            let text = buffer.lines[i]
            var colors = [UInt8](repeating: 0, count: text.count)
            index.colorYAML(i, text: text, colors: &colors)
            return Kind(rawValue: colors[col])
        }
        XCTAssertEqual(index.fold(0), 524)
        XCTAssertEqual(index.fold(1), 521)
        XCTAssertEqual(color(512, 4), .string)
        XCTAssertEqual(color(522, 2), .yamlKey)
        XCTAssertEqual(color(522, 9), .keyword)
        XCTAssertEqual(color(522, 15), .number)
        XCTAssertEqual(color(524, 2), .string)
        XCTAssertEqual(color(525, 0), .comment)
        _ = buffer.replace(Pos(1, 8), Pos(1, 10), with: Array("42".utf16))
        index = try XCTUnwrap(index.updated(buffer.lines, from: 1, through: 1))
        XCTAssertNil(index.fold(1))
        XCTAssertEqual(color(512, 4), .comment)
        XCTAssertEqual(index.fold(0), 524)
    }
}
