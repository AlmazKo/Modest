import XCTest
@testable import Modest

final class StreamingSaveTests: XCTestCase {
    func testNativeAndIndexedStreamsMatchReference() throws {
        for indexed in [true, false] {
            let input = String(repeating: "a", count: 32767) + "🚀\r\nПривет\n\nend\n"
            let buffer = TextBuffer(data: Data(input.utf8), index: indexed)
            _ = buffer.replace(Pos(1, 0), Pos(1, 6), with: Array("中文".utf16))
            for encoding in [FileEncoding.utf8, .init(encoding: .utf8, bom: true), .utf16BE,
                             .init(encoding: .utf16LittleEndian, bom: true), .init(encoding: .utf32LittleEndian, bom: true)] {
                for crlf in [true, false] {
                    let expected = [String(repeating: "a", count: 32767) + "🚀", "中文", "", "end", ""]
                        .joined(separator: crlf ? "\r\n" : "\n")
                    var result = Data()
                    try buffer.lines.encodedParts(as: encoding, crlf: crlf) { result.append(contentsOf: $0) }
                    XCTAssertEqual(result, Data(encoding.bomBytes) + (try XCTUnwrap(expected.data(using: encoding.encoding))))
                }
            }
        }
    }

    func testLongEditedLineAndLegacyEncodings() throws {
        let buffer = TextBuffer(data: Data("x".utf8), index: true)
        let long = String(repeating: "я", count: 32767) + "🚀" + String(repeating: "x", count: 200000)
        _ = buffer.replace(Pos(0, 0), buffer.end, with: Array(long.utf16))
        var bytes = Data()
        try buffer.lines.encodedParts(as: .utf8, crlf: false) {
            XCTAssertLessThanOrEqual($0.count, 131072)
            bytes.append(contentsOf: $0)
        }
        XCTAssertEqual(bytes, Data(long.utf8))
        for encoding in FileEncoding.offered {
            let text = String(repeating: "AZ\n", count: 12000)
            var result = Data()
            try TextBuffer(string: text).lines.encodedParts(as: encoding, crlf: false) { result.append(contentsOf: $0) }
            XCTAssertEqual(result, Data(encoding.bomBytes) + (try XCTUnwrap(text.data(using: encoding.encoding))))
        }
    }

    func testUnrepresentableLastChunkLeavesOriginalUntouched() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("original".utf8).write(to: file)
        let buffer = TextBuffer(string: String(repeating: "a", count: 200000) + "🚀")
        XCTAssertFalse(buffer.lines.fits(.windows1251))
        XCTAssertThrowsError(try DocumentFile.save(buffer, as: .windows1251, to: file, replacing: Stamp(file)))
        XCTAssertEqual(try Data(contentsOf: file), Data("original".utf8))
    }
}
