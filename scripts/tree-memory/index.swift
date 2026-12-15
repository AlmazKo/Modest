// swiftc -O Sources/{TextBuffer,Encoding,Search}.swift scripts/tree-memory/index.swift -o build/index-tests && build/index-tests
import Foundation

@main
struct IndexTests {
    static func main() throws {
        let fixtures = ["", "one", "\n\n", "a\r\nb\r\n", "Привет 🌙\nİ K\nABC abc", "😀aБ ABC αabc🌙abc", String(repeating: "abc🙂漢", count: 5000)]
        for text in fixtures {
            let bytes = Data(text.utf8)
            let native = TextBuffer(data: bytes), indexed = TextBuffer(data: bytes, index: true)
            precondition(indexed.lines.indexed && indexed.lines == native.lines)
            precondition(indexed.data() == bytes)
            for i in indexed.lines.indices {
                precondition(indexed.lines.length(i) == native.lines[i].count)
                precondition(indexed.lines.display(i, columns: 123).prefix(123) == native.lines[i].prefix(123))
            }
            for pattern in ["abc", "ABC", "b", "K", "k", "漢", "🌙", "привет", "missing", "[0-9]+"] {
                for q in [SearchQuery(text: pattern), SearchQuery(text: pattern, matchCase: true),
                          SearchQuery(text: pattern, words: true), SearchQuery(text: pattern, regex: true)] {
                    let finder = Searcher(q)
                    let a = finder.search(native.lines, from: Pos(0, 0), to: native.end)
                    let b = finder.search(indexed.lines, from: Pos(0, 0), to: indexed.end)
                    precondition(a == b)
                }
            }
            let original = indexed.lines
            for insert in ["\nfoo\nbar", "β", "x\r\n😀", ""] {
                let b = indexed.clamp(Pos(1, 2))
                for buffer in [indexed, native] { _ = buffer.replace(Pos(0, 0), b, with: Array(insert.utf16)) }
                precondition(native.lines == indexed.lines && native.data() == indexed.data())
                precondition(indexed.lines.unitCount == native.lines.reduce(-1) { $0 + $1.count + 1 })
                precondition(original == TextBuffer(data: bytes).lines)
                let q = Searcher(SearchQuery(text: "bar"))
                precondition(q.search(indexed.lines, from: Pos(0, 0), to: indexed.end) == q.search(native.lines, from: Pos(0, 0), to: native.end))
            }
        }
        // Exercise every SIMD lane, the scalar tail and unaligned row starts.
        for offset in 0...129 {
            let prefix = "x\n" + String(repeating: "a", count: offset)
            let suffix = String(repeating: "z", count: 129 - offset)
            let text = prefix + "я🌙" + suffix
            let buffer = TextBuffer(data: Data(text.utf8), index: true)
            precondition(buffer.lines.indexed && buffer.lines.unitCount == text.utf16.count)
            precondition(buffer.lines.length(1) == text.utf16.count - 2)
            let invalid = Data(prefix.utf8) + Data([0x80]) + Data(suffix.utf8)
            precondition(!TextBuffer(data: invalid, index: true).lines.indexed)
        }
        let cpus = ProcessInfo.processInfo.activeProcessorCount
        precondition(TextLines.partitionCount(for: (64 << 20) - 1) == 1)
        precondition(TextLines.partitionCount(for: 64 << 20) == min(cpus, 4))
        precondition(TextLines.partitionCount(for: (256 << 20) - 1) == min(cpus, 4))
        precondition(TextLines.partitionCount(for: 256 << 20) == min(cpus, 8))
        // A single record crosses several nominal split points. Include a BOM,
        // CRLF, a trailing empty row and an invalid sequence in the last part.
        let record = String(repeating: "abc🌙", count: 800_000)
        let block = String(repeating: "xЯ\r\n", count: 100_000)
        let large = Data([0xef, 0xbb, 0xbf]) + Data((block + record + "\r\n" + block).utf8)
        let serial = TextBuffer(data: large, index: true)
        var crlf = false
        let parallel = TextLines(indexing: large, bom: true, crlf: &crlf, partitions: 8)!
        precondition(crlf && parallel == serial.lines)
        precondition(parallel.indexed && serial.crlf && parallel.count == 200_002)
        precondition(parallel.length(100_000) == record.utf16.count)
        precondition(parallel.unitCount == 600_001 + record.utf16.count)
        precondition(serial.startedWithBOM && serial.data() == large.dropFirst(3))
        let invalid = large + Data([0xff])
        precondition(!TextBuffer(data: invalid, index: true).lines.indexed)
        precondition(TextLines(indexing: invalid, bom: true, crlf: &crlf, partitions: 8) == nil)

        // Compare SIMD candidate filtering with the UTF-16 scanner at every alignment.
        let cases = (0...65).map { offset in
            String(repeating: "x", count: offset) + "aZ az AZ [x] {x} 🙂Kk token TOKEN Яя " + String(repeating: "a", count: 65)
        }.joined(separator: "\n")
        let indexed = TextBuffer(data: Data(cases.utf8), index: true)
        let plain = TextBuffer(data: Data(cases.utf8))
        for buffer in [indexed, plain] {
            _ = buffer.replace(Pos(0, 0), Pos(0, 1), with: Array("яtoken".utf16))
        }
        for word in ["az", "[x]", "{x}", "aa", "kk", "token", "Яя", "🙂", String(repeating: "a", count: 33)] {
            for exact in [true, false] {
                let finder = Searcher(SearchQuery(text: word, matchCase: exact))
                let matches = finder.search(indexed.lines, from: Pos(0, 0), to: indexed.end)
                precondition(matches == finder.search(plain.lines, from: Pos(0, 0), to: plain.end))
            }
        }
        let bom = Data([0xef, 0xbb, 0xbf]) + Data("one\r\ntwo".utf8)
        let decoded = TextBuffer.decode(bom, index: true)!
        precondition(decoded.buffer.data(as: decoded.encoding) == bom)
        precondition(!TextBuffer(data: Data([0xff, 0x80]), index: true).lines.indexed)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("large.log")
        let bytes = Data(repeating: 65, count: DocumentFile.indexedSize) + Data("\nlast".utf8)
        try bytes.write(to: url)
        let snapshot = try DocumentFile.read(url)
        try Data("changed".utf8).write(to: url)
        let b = TextBuffer(data: snapshot, index: true)
        precondition(b.lines.indexed && b.data() == bytes)
        let query = Searcher(SearchQuery(text: "last"))
        precondition(query.search(b.lines, from: Pos(0, 0), to: b.end) == [Match(line: 1, start: 0, end: 4)])
        // The last reader owns the pages even after the tab drops its snapshot.
        let retained: TextLines = try autoreleasepool {
            try bytes.write(to: url)
            let data = try DocumentFile.read(url)
            let decoded = TextBuffer.decode(data, index: true)!
            try FileManager.default.removeItem(at: url)
            return decoded.buffer.lines
        }
        precondition(retained.indexed && retained[1] == Array("last".utf16))
        precondition(retained.withBytes(0) { $0.count } == DocumentFile.indexedSize)
        print("Indexed buffer, search, edits, encoding and snapshot checks passed.")
    }
}
