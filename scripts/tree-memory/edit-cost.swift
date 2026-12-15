// swiftc -O -whole-module-optimization Sources/{TextBuffer,Encoding,Search}.swift scripts/tree-memory/edit-cost.swift -o build/edit-cost
import Foundation

@main
struct EditCost {
    static func main() {
        let count = 432_000
        let record = "2026-01-02 INFO request=12345678 endpoint=/api/item status=200 elapsed=120ms"
        let input = String(repeating: record + "\n", count: count)
        let bytes = Data(input.utf8)
        let buffer = TextBuffer(data: bytes, index: true)
        precondition(buffer.lines.indexed)
        let mid = Pos(count / 2, 0)
        _ = buffer.replace(mid, mid, with: [88])
        let expected = bytes.prefix(bytes.count / 2) + Data([88]) + bytes.suffix(bytes.count / 2)
        let literal = Searcher(SearchQuery(text: "missing"))
        let word = Searcher(SearchQuery(text: "missing", words: true))
        let hit = Searcher(SearchQuery(text: "INFO", words: true))
        print("operation,trial,ms")
        func measure<T>(_ name: String, _ body: () -> T, check: (T) -> Bool) {
            for i in 0...10 {
                let start = DispatchTime.now().uptimeNanoseconds
                let result = body()
                let elapsed = DispatchTime.now().uptimeNanoseconds - start
                precondition(check(result))
                if i > 0 { print("\(name),\(i),\(Double(elapsed) / 1e6)") }
            }
        }
        measure("index", { TextBuffer(data: bytes, index: true) }, check: { $0.lines.count == count + 1 })
        measure("encode", { buffer.data(as: .utf8) }, check: { $0 == expected })
        for (name, finder) in [("literal", literal), ("word", word), ("frequent", hit)] {
            measure(name, { finder.search(buffer.lines, from: Pos(0, 0), to: buffer.end) },
                    check: { $0.count == (name == "frequent" ? min(Searcher.limit, count) : 0) })
        }
    }
}
