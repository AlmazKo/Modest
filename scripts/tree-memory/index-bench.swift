// Measure indexing separately from disk I/O. See scripts/benchmark/README.md.
import Foundation

@main
struct IndexBenchmark {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            fputs("Usage: index-bench FILE\n", stderr)
            exit(2)
        }
        let bytes = try DocumentFile.read(URL(fileURLWithPath: CommandLine.arguments[1]))
        let bom = bytes.starts(with: [0xef, 0xbb, 0xbf])
        let counts = [1, 2, 4, 6, 8, 12, 16, 24, 36, 64]
        var expected: (Int, Int, Bool)?
        print("bytes,partitions,run,ms,lines,units")
        for run in 1...3 {
            for count in run == 2 ? Array(counts.reversed()) : counts {
                var crlf = false
                let t = DispatchTime.now().uptimeNanoseconds
                guard let lines = TextLines(indexing: bytes, bom: bom, crlf: &crlf, partitions: count) else {
                    fputs("Expected valid indexed UTF-8 input\n", stderr)
                    exit(1)
                }
                let duration = Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6
                let summary = (lines.count, lines.unitCount, crlf)
                if let expected { precondition(expected == summary) } else { expected = summary }
                print("\(bytes.count),\(count),\(run),\(duration),\(lines.count),\(lines.unitCount)")
            }
        }
    }
}
