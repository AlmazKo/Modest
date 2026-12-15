// swiftc -O Sources/{TextBuffer,Encoding,Search}.swift scripts/tree-memory/query-bench.swift -o build/search-bench
import Foundation

@main
struct SearchBenchmark {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            fputs("Usage: search-bench FILE\n", stderr)
            exit(2)
        }
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        let data = try DocumentFile.read(url)
        guard let decoded = TextBuffer.decode(data, index: true), decoded.buffer.lines.indexed else {
            fputs("Expected indexed UTF-8 input\n", stderr)
            exit(1)
        }
        let buffer = decoded.buffer
        print("bytes,query,run,ms")
        for text in ["ModestAbsentNeedle728014", "message", "session_id", "token", "user", "a", "\u{437}\u{430}\u{43F}\u{440}\u{43E}\u{441}"] {
            let searcher = Searcher(SearchQuery(text: text))
            for run in 1...3 {
                let t = DispatchTime.now().uptimeNanoseconds
                let matches = searcher.search(buffer.lines, from: Pos(0, 0), to: buffer.end)
                withExtendedLifetime(matches) {
                    let elapsed = Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6
                    print("\(data.count),\(text),\(run),\(elapsed)")
                }
            }
        }
    }
}
