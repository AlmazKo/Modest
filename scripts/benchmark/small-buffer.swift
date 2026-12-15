// Measure the editor buffer without AppKit, the parser or the renderer.
import Foundation

@main
struct SmallBuffer {
    static func heap() -> malloc_statistics_t {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return stats
    }

    static func measure(_ data: Data, indexed: Bool) {
        let n = 16
        var buffers = [TextBuffer]()
        buffers.reserveCapacity(n)
        let before = heap()
        for _ in 0..<n {
            // Each indexed buffer has to own its own bytes, just as separate files do.
            let bytes = data.withUnsafeBytes { Data($0) }
            buffers.append(TextBuffer(data: bytes, index: indexed))
        }
        let after = heap()
        withExtendedLifetime(buffers) {
            let buffer = buffers[0]
            precondition(buffer.lines.indexed == indexed && buffer.data() == data)
            var loads = [Double](), reads = [Double](), edits = [Double]()
            for _ in 0..<31 {
                let t = DispatchTime.now().uptimeNanoseconds
                let b = TextBuffer(data: data, index: indexed)
                let u = DispatchTime.now().uptimeNanoseconds
                let count = b.lines.reduce(0) { $0 + $1.count }
                let v = DispatchTime.now().uptimeNanoseconds
                precondition(count + b.lines.count - 1 == data.count)
                let p = Pos(b.lines.count / 2, 0)
                for _ in 0..<100 {
                    let end = b.replace(p, p, with: [97]).end
                    _ = b.replace(p, end, with: [])
                }
                let w = DispatchTime.now().uptimeNanoseconds
                loads.append(Double(u - t) / 1000)
                reads.append(Double(v - u) / 1000)
                edits.append(Double(w - v) / 200_000)
            }
            let bytes = (Int(after.size_in_use) - Int(before.size_in_use)) / n
            let blocks = (Int(after.blocks_in_use) - Int(before.blocks_in_use)) / n
            print(String(format: "%@,%d,%d,%d,%d,%.2f,%.2f,%.3f", indexed ? "indexed" : "native",
                         data.count / 1024, buffer.lines.count, bytes, blocks,
                         loads.sorted()[15], reads.sorted()[15], edits.sorted()[15]))
        }
    }

    static func main() throws {
        print("file,layout,KiB,lines,heap_B,blocks,load_us,visit_lines_us,edit_us")
        for path in CommandLine.arguments.dropFirst() {
            let file = URL(fileURLWithPath: path)
            let data = try Data(contentsOf: file)
            for indexed in [false, true] {
                print(file.lastPathComponent, terminator: ",")
                measure(data, indexed: indexed)
            }
        }
    }
}
