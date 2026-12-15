// swiftc -O Sources/{TextBuffer,Wrap}.swift scripts/benchmark/line-blocks.swift -o build/line-blocks
import Foundation

@main
struct LineBlockBenchmark {
    static func median(_ label: String, _ operation: () -> UInt64) {
        for _ in 0..<3 { _ = operation() }
        let samples = (0..<51).map { _ in operation() }.sorted()
        print(label, Double(samples[samples.count / 2]) / 1000, "µs")
    }

    static func main() {
        for (count, indexed) in [(200_000, false), (1_000_000, true)] {
            let data = Data(String(repeating: "0123456789012345678\n", count: count).utf8)
            print(count, "lines, indexed:", indexed)
            for (name, line, snapshot, unit) in [("typing", 0, false, 120), ("typing with snapshot", 0, true, 120),
                                                 ("split first", 0, false, 10), ("split last", count - 1, false, 10)] {
                let buffer = TextBuffer(data: data, index: indexed)
                let pos = Pos(line, 1), insertion = [UInt16(unit)]
                median(name) {
                    let held = snapshot ? buffer.lines : nil
                    let start = DispatchTime.now().uptimeNanoseconds
                    let end = buffer.replace(pos, pos, with: insertion).end
                    let elapsed = DispatchTime.now().uptimeNanoseconds - start
                    withExtendedLifetime(held) {}
                    _ = buffer.replace(pos, end, with: [])
                    return elapsed
                }
                precondition(buffer.data() == data)
            }
            let buffer = TextBuffer(data: data, index: indexed)
            let layout = WrapLayout(lines: buffer.lines, cols: 100) { _ in nil }
            median("full layout") {
                let start = DispatchTime.now().uptimeNanoseconds
                let full = WrapLayout(lines: buffer.lines, cols: 100) { _ in nil }
                let elapsed = DispatchTime.now().uptimeNanoseconds - start
                precondition(full.totalRows == count + 1)
                return elapsed
            }
            let pos = Pos(0, 0)
            for (name, value) in [("reflow", String(repeating: "x", count: 210)), ("layout after split", "a\nb")] {
                let insertion = Array(value.utf16)
                median(name) {
                    let end = buffer.replace(pos, pos, with: insertion).end
                    let start = DispatchTime.now().uptimeNanoseconds
                    layout.replace(0...0, through: end.line, lines: buffer.lines)
                    let elapsed = DispatchTime.now().uptimeNanoseconds - start
                    _ = buffer.replace(pos, end, with: [])
                    layout.replace(0...end.line, through: 0, lines: buffer.lines)
                    precondition(layout.totalRows == count + 1)
                    return elapsed
                }
            }
        }
    }
}
