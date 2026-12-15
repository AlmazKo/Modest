// Measure native small-tab packing and validate restoration independently of AppKit.
import Foundation

@main
struct Suspension {
    static func heap() -> malloc_statistics_t {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return stats
    }

    static func check(_ b: TextBuffer) {
        let snapshot = b.lines, marks = b.marks, saved = b.data(), edits = b.edits
        b.suspend()
        b.suspend()
        precondition(b.data() == saved && b.lines == snapshot)
        precondition(b.marks == marks && b.edits == edits && b.lines.indexed == snapshot.indexed)
        b.suspend()
        _ = b.replace(Pos(0, 0), Pos(0, 0), with: [97])
        precondition(b.lines[0] == [97] + snapshot[0] && b.lines.count == snapshot.count)
    }

    static func main() throws {
        for n in [0, 32767, 32768, 524288, 1048577] {
            let b = TextBuffer(string: String(repeating: "a", count: n))
            check(b)
        }
        let mixed = Data(([0xef, 0xbb, 0xbf] as [UInt8]) +
                         Array(String(repeating: "\u{feff}текст 😀 e\u{301}\r\n\r\r\n\n", count: 5000).utf8))
        check(TextBuffer(data: mixed, index: true))
        let edited = TextBuffer(data: mixed)
        _ = edited.replace(Pos(1, 0), Pos(2, 0), with: [97, 10, 98])
        check(edited)
        let split = TextBuffer(string: String(repeating: "z", count: 50000))
        _ = split.replace(Pos(0, 0), Pos(0, 0), with: [0xd800])
        check(split)

        print("file,active_B,suspended_B,pack_us,restore_us")
        for path in CommandLine.arguments.dropFirst() {
            let url = URL(fileURLWithPath: path)
            let data = try Data(contentsOf: url)
            let before = heap()
            let buffers = (0..<16).map { _ in TextBuffer(data: data) }
            let active = heap()
            for b in buffers { b.suspend() }
            let suspended = heap()
            var pack = [Double](), restore = [Double]()
            for b in buffers {
                precondition(b.data() == data)
                let start = DispatchTime.now().uptimeNanoseconds
                b.suspend()
                let mid = DispatchTime.now().uptimeNanoseconds
                let rows = b.lines.count
                let end = DispatchTime.now().uptimeNanoseconds
                precondition(rows == b.marks.count && b.data() == data)
                pack.append(Double(mid - start) / 1000)
                restore.append(Double(end - mid) / 1000)
            }
            print(String(format: "%@,%d,%d,%.1f,%.1f", url.lastPathComponent,
                         (Int(active.size_in_use) - Int(before.size_in_use)) / buffers.count,
                         (Int(suspended.size_in_use) - Int(before.size_in_use)) / buffers.count,
                         pack.sorted()[8], restore.sorted()[8]))
        }
    }
}
