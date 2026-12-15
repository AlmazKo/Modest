import XCTest
@testable import Modest

final class EncodingTests: XCTestCase {
    func testEveryOfferedEncodingRoundTripsAnEditAndUndo() throws {
        for encoding in FileEncoding.offered {
            let input = "alpha\r\nbeta\r\n"
            let bytes = Data(encoding.bomBytes) + (try XCTUnwrap(input.data(using: encoding.encoding), encoding.name))
            let decoded = try XCTUnwrap(TextBuffer.decode(bytes, as: encoding), encoding.name)
            XCTAssertTrue(decoded.exact, encoding.name)
            XCTAssertEqual(decoded.encoding, encoding)
            let buffer = decoded.buffer
            let change = buffer.replace(Pos(0, 1), Pos(1, 2), with: Array("BC\nDE".utf16))
            let expected = try XCTUnwrap("aBC\r\nDEta\r\n".data(using: encoding.encoding))
            XCTAssertEqual(buffer.data(as: encoding), Data(encoding.bomBytes) + expected, encoding.name)
            _ = buffer.replace(Pos(0, 1), change.end, with: change.removed)
            XCTAssertEqual(buffer.data(as: encoding), bytes, encoding.name)
        }
    }

    func testMarkedUnicodeFilesWithEmptyAndNonBMPContent() throws {
        for codec: String.Encoding in [.utf8, .utf16LittleEndian, .utf16BigEndian, .utf32LittleEndian, .utf32BigEndian] {
            let encoding = FileEncoding(encoding: codec, bom: true)
            for value in ["", "🧩表\n", "абв\r\nδ", "é e\u{301}"] {
                let input = Data(encoding.bomBytes) + (try XCTUnwrap(value.data(using: codec)))
                let result = try XCTUnwrap(TextBuffer.decode(input))
                XCTAssertEqual(result.encoding, encoding)
                XCTAssertTrue(result.exact)
                XCTAssertEqual(result.buffer.data(as: result.encoding), input)
            }
        }
    }

    func testUnmarkedWideAndSingleByteText() throws {
        for encoding in [FileEncoding.utf16LE, .utf16BE, .windows1251, .windows1252, .koi8r, .cp866] {
            let value = encoding.isWide ? "line one\r\nline two" : encoding == .windows1252 ? "café" : "привет мир"
            let bytes = try XCTUnwrap(value.data(using: encoding.encoding))
            let result = try XCTUnwrap(TextBuffer.decode(bytes))
            XCTAssertEqual(result.encoding, encoding)
            XCTAssertEqual(result.buffer.data(), Data(value.utf8))
            XCTAssertEqual(result.buffer.data(as: result.encoding), bytes)
        }
    }

    func testLegacyEncodingsWithNonASCIIEdits() throws {
        for (codec, before, after): (String.Encoding, String, String) in [
            (.shiftJIS, "東京", "京都"), (.japaneseEUC, "日本", "大阪"),
            (.windowsCP1251, "строка", "правка"), (.isoLatin1, "café", "niño"),
        ] {
            let bytes = try XCTUnwrap(before.data(using: codec))
            let encoding = FileEncoding(encoding: codec)
            let result = try XCTUnwrap(TextBuffer.decode(bytes, as: encoding))
            XCTAssertTrue(result.exact)
            _ = result.buffer.replace(Pos(0, 0), result.buffer.end, with: Array(after.utf16))
            XCTAssertEqual(result.buffer.data(as: encoding), try XCTUnwrap(after.data(using: codec)))
            XCTAssertNil(TextBuffer(string: "🚀").data(as: encoding))
        }
    }

    func testBinaryAndMalformedInput() throws {
        for bytes in [Data([0x89, 0x50, 0x4e, 0x47, 0, 1, 2, 3]), Data(repeating: 0, count: 512)] {
            XCTAssertFalse(FileEncoding.isText(bytes))
            XCTAssertNil(DocumentFile.first(of: bytes))
        }
        for bytes in [Data("αλφα".utf8) + Data([0xc3]), Data([0xff, 0xfe, 0x61]), Data([0xef, 0xbb, 0xbf, 0xff])] {
            XCTAssertFalse(try XCTUnwrap(TextBuffer.decode(bytes)).exact)
        }
    }

    func testEmptyLinesFinalNewlinesAndCRLFInBothStorageModes() throws {
        for input in ["", "\n", "\r\n", "x", "a\n\n", "a\r\n\r\n", "🌍\t雪\nβ"] {
            for index in [false, true] {
                let data = Data(input.utf8)
                let buffer = try XCTUnwrap(TextBuffer.decode(data, index: index)).buffer
                XCTAssertEqual(buffer.lines.indexed, index)
                XCTAssertEqual(buffer.data(), data)
                let start = buffer.end
                let edit = buffer.replace(start, start, with: Array("\n🚀".utf16))
                XCTAssertEqual(buffer.data(), data + Data((input.contains("\r\n") ? "\r\n🚀" : "\n🚀").utf8))
                _ = buffer.replace(start, edit.end, with: edit.removed)
                XCTAssertEqual(buffer.data(), data)
            }
        }
    }

    func testIndexedSavePreservesBOMAndNormalizesRunsAroundEdits() throws {
        for separator in ["\n", "\r\n"] {
            let other = separator == "\n" ? "\r\n" : "\n"
            let bom = Data([0xef, 0xbb, 0xbf])
            let source = ["first", "", "🚀", "old", "雪", "", "last", ""]
            let mixed = source.prefix(4).joined(separator: separator) + other + source.suffix(4).joined(separator: other)
            let decoded = try XCTUnwrap(TextBuffer.decode(bom + Data(mixed.utf8), index: true))
            XCTAssertTrue(decoded.buffer.lines.indexed)
            _ = decoded.buffer.replace(Pos(3, 0), Pos(3, 3), with: Array("new\nrow".utf16))
            let expected = ["first", "", "🚀", "new", "row", "雪", "", "last", ""].joined(separator: separator)
            XCTAssertEqual(decoded.buffer.data(as: decoded.encoding), bom + Data(expected.utf8))
        }
    }

    func testRemovedEmptyRowDoesNotTurnTwoLFsIntoOneCRLF() throws {
        var crlf = false
        var lines = try XCTUnwrap(TextLines(indexing: Data("a\n\nb".utf8), bom: false, crlf: &crlf))
        lines.replaceSubrange(1...1, with: [])
        XCTAssertEqual(lines.encoded(crlf: true), Data("a\r\nb".utf8))
    }

    func testMixedEndingsFollowFirstLineBreak() throws {
        for (input, expected) in [("a\nb\r\nc", "a\nb\nc"), ("a\r\nb\nc", "a\r\nb\r\nc")] {
            let bytes = Data(input.utf8)
            for buffer in [TextBuffer(string: input), TextBuffer(data: bytes), TextBuffer(data: bytes, index: true)] {
                XCTAssertEqual(buffer.data(), Data(expected.utf8))
            }
            var crlf = false
            let lines = try XCTUnwrap(TextLines(indexing: bytes, bom: false, crlf: &crlf, partitions: 3))
            XCTAssertEqual(lines.encoded(crlf: crlf), Data(expected.utf8))
        }
    }
}
