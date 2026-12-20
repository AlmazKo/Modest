import Foundation

/// Local row offsets stay relative to each block. A Fenwick tree sums block
/// heights, so reflowing a line never shifts the rest of the document.
final class WrapLayout {
    let cols: Int
    private struct Block {
        var offsets: [Int32] = [0]
        var breaks = [Int: [Int32]]()
        var count: Int { offsets.count - 1 }
        var height: Int { Int(offsets.last!) }

        mutating func append(_ starts: [Int32]?, minimum: Int = 0) {
            if let starts, !starts.isEmpty { breaks[count] = starts }
            offsets.append(offsets.last! + Int32(max(minimum, starts?.count ?? 1)))
        }

        // nil means one row, [] means a hidden line.
        func entry(_ i: Int) -> [Int32]? {
            offsets[i] == offsets[i + 1] ? [] : breaks[i]
        }
    }

    private var blocks = [Block]()
    private var first = [Int]()
    private var sums = [Int]()
    private(set) var totalRows = 0

    init(lines: TextLines, cols: Int, hidden: [Bool]? = nil, alongside: TextLines? = nil, map: (Int) -> [Int32]?) {
        self.cols = cols
        for start in stride(from: 0, to: lines.count, by: 256) {
            var block = Block()
            block.offsets.reserveCapacity(257)
            for i in start..<min(start + 256, lines.count) {
                if hidden?[i] == true { block.append([]) }
                else if let alongside {
                    // Reserve the taller wrapped line's height on both sides of a read-only diff.
                    let other = measure(alongside[i]) { nil }
                    block.append(measure(lines[i]) { nil }, minimum: other?.count ?? 1)
                } else if lines.indexed && lines.length(i) * tabWidth <= cols { block.append(nil) }
                else { block.append(measure(lines[i]) { map(i) }) }
            }
            blocks.append(block)
        }
        rebuildIndex()
    }

    private func measure(_ l: [UInt16], map: () -> [Int32]?) -> [Int32]? {
        let mayWrap = l.count > cols || (l.count * tabWidth > cols && l.contains(9))
        let mapped = mayWrap || l.contains(124) ? map() : nil
        guard mapped != nil || mayWrap else { return nil }
        let starts = Self.starts(l, cols, mapped)
        return starts.count > 1 ? starts : nil
    }

    private func rebuildIndex() {
        first = [Int](repeating: 0, count: blocks.count)
        sums = [Int](repeating: 0, count: blocks.count + 1)
        var line = 0
        totalRows = 0
        for b in blocks.indices {
            first[b] = line
            line += blocks[b].count
            totalRows += blocks[b].height
            let i = b + 1, parent = i + (i & -i)
            sums[i] += blocks[b].height
            if parent < sums.count { sums[parent] += sums[i] }
        }
    }

    private func block(_ line: Int) -> Int {
        var lo = 0, hi = first.count
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if first[mid] <= line { lo = mid } else { hi = mid }
        }
        return lo
    }

    func rowTop(_ line: Int) -> Int {
        let b = block(line)
        var result = Int(blocks[b].offsets[line - first[b]]), i = b
        while i > 0 { result += sums[i]; i &= i - 1 }
        return result
    }

    func lineAt(row: Int) -> (line: Int, sub: Int) {
        var b = 0, remaining = row
        var step = 1 << (Int.bitWidth - blocks.count.leadingZeroBitCount - 1)
        while step > 0 {
            let next = b + step
            if next < blocks.count && sums[next] <= remaining {
                remaining -= sums[next]
                b = next
            }
            step >>= 1
        }
        let offsets = blocks[b].offsets
        var lo = 0, hi = offsets.count - 1
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if Int(offsets[mid]) <= remaining { lo = mid } else { hi = mid }
        }
        return (first[b] + lo, remaining - Int(offsets[lo]))
    }

    func starts(_ line: Int) -> [Int32]? {
        let b = block(line)
        return blocks[b].breaks[line - first[b]]
    }

    func rows(_ line: Int) -> Int {
        let b = block(line), i = line - first[b]
        return Int(blocks[b].offsets[i + 1] - blocks[b].offsets[i])
    }

    func relayout(_ line: Int, _ l: [UInt16], map: [Int32]?) {
        let b = block(line), i = line - first[b]
        let old = Int(blocks[b].offsets[i + 1] - blocks[b].offsets[i])
        guard old > 0 else { return }
        let starts = measure(l) { map }
        blocks[b].breaks[i] = starts
        let delta = (starts?.count ?? 1) - old
        guard delta != 0 else { return }
        for j in (i + 1)...blocks[b].count { blocks[b].offsets[j] += Int32(delta) }
        totalRows += delta
        var j = b + 1
        while j < sums.count { sums[j] += delta; j += j & -j }
    }

    /// Reuse measured rows outside the edit, including folded lines.
    func replace(_ old: ClosedRange<Int>, through end: Int, lines: TextLines) {
        if old.count == 1 && end == old.lowerBound {
            relayout(end, lines[end], map: nil)
            return
        }
        var a = block(old.lowerBound), b = block(old.upperBound)
        let size = first[b] + blocks[b].count - first[a] + end - old.upperBound
        if size < 128 {
            if b + 1 < blocks.count { b += 1 }
            else if a > 0 { a -= 1 }
        }
        // Divide evenly. Repeated Return at the start of a full block
        // would otherwise split off a one-line tail on every keystroke.
        let count = first[b] + blocks[b].count - first[a] + end - old.upperBound
        let parts = (count + 511) / 512
        let limit = (count + parts - 1) / parts
        var replacement = [Block](), current = Block()
        func append(_ starts: [Int32]?) {
            if current.count == limit { replacement.append(current); current = Block() }
            current.append(starts)
        }
        for i in first[a]..<old.lowerBound {
            let k = block(i)
            append(blocks[k].entry(i - first[k]))
        }
        for i in old.lowerBound...end { append(measure(lines[i]) { nil }) }
        for i in (old.upperBound + 1)..<(first[b] + blocks[b].count) {
            let k = block(i)
            append(blocks[k].entry(i - first[k]))
        }
        replacement.append(current)
        blocks.replaceSubrange(a...b, with: replacement)
        rebuildIndex()
    }

    /// Breaks after the last space that still fits, or mid-word when a single word is wider than the row.
    private static func starts(_ l: [UInt16], _ cols: Int, _ map: [Int32]?) -> [Int32] {
        var starts: [Int32] = [0]
        var rowStart = 0, lastBreak = -1, v = 0, i = 0
        while i < l.count {
            let c = l[i]
            if let map { v = Int(map[i]) }
            let pair = c & 0xFC00 == 0xD800 && i + 1 < l.count
            let end = c == 9 ? (map.map { Int($0[i + 1]) } ?? (v / tabWidth + 1) * tabWidth) : v + (pair || isWideUnit(c) ? 2 : 1)
            while end - rowStart > cols && v > rowStart {
                let b = lastBreak > rowStart ? lastBreak : v
                starts.append(Int32(b))
                rowStart = b
                lastBreak = -1
            }
            if c == 32 || c == 9 { lastBreak = end }
            v = end
            i += pair ? 2 : 1
        }
        return starts
    }
}
