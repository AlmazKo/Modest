import Foundation

/// JSON and JSONL keep only cross-line pairs. The current record's inline
/// objects are scanned on demand. YAML uses block minima to skip deep sections.
struct StructuredLight: Sendable {
    private static let width = 256
    private let yaml: Bool
    private var blocks = [Block]()
    private var nodes = [Node]()

    init(yaml: Bool) { self.yaml = yaml }

    private struct State: Equatable, Sendable {
        var comment = false
        var scalarIndent = -1
        var quote: UInt16 = 0
    }

    private struct Block: Sendable {
        let initial: State
        var changes = [(Int, State)]()
        var end: State { changes.last?.1 ?? initial }
        var events = [Event]()
        var overflow = false
        var indents = [UInt16]()
        var minimum = UInt16.max
        var lastContent = -1
    }

    private struct Event: Sendable {
        let position: UInt64
        let unit: UInt16
        var opens: Bool { unit == 91 || unit == 123 }
    }

    private struct Node: Sendable {
        let start: UInt64
        var end: UInt64 = 0
        let parent: Int32
    }

    private static func pack(_ p: Pos) -> UInt64 { UInt64(p.line) << 32 | UInt64(p.col) }
    private static func unpack(_ p: UInt64) -> Pos { Pos(Int(p >> 32), Int(p & 0xffff_ffff)) }

    func updated(_ lines: TextLines, from first: Int, through last: Int) -> Self? {
        var result = Self(yaml: yaml)
        var state = State()
        var remaining = 1_000_000
        for start in stride(from: 0, to: lines.count, by: Self.width) {
            if Task.isCancelled { return nil }
            let end = min(start + Self.width, lines.count), i = start / Self.width
            if (end <= first || start > last), i < blocks.count, blocks[i].initial == state,
               !blocks[i].overflow, blocks[i].events.count <= remaining {
                result.blocks.append(blocks[i])
                remaining -= blocks[i].events.count
                state = blocks[i].end
                continue
            }
            var block = Block(initial: state)
            if yaml { block.indents.reserveCapacity(Self.width) }
            for line in start..<end {
                let before = state
                func scan<T: FixedWidthInteger>(_ row: UnsafeBufferPointer<T>) {
                    if yaml {
                        let indent = Self.yamlLine(row, &state, nil)
                        block.indents.append(indent)
                        block.minimum = min(block.minimum, indent)
                        if indent != .max { block.lastContent = line }
                    } else {
                        Self.json(row, comment: &state.comment) { col, unit in
                            if block.overflow { return }
                            if unit == 93 || unit == 125, let open = block.events.last, open.opens,
                               open.unit + 2 == unit, open.position >> 32 == UInt64(line) {
                                block.events.removeLast()
                            } else if block.events.count < min(remaining, 16384) {
                                block.events.append(Event(position: Self.pack(Pos(line, col)), unit: unit))
                            } else {
                                block.overflow = true
                                block.events.removeAll()
                            }
                        }
                    }
                }
                if !lines.indexed || lines.withBytes(line, { bytes in
                    guard bytes.count == lines.length(line) else { return false }
                    scan(bytes.bindMemory(to: UInt8.self))
                    return true
                }) != true { lines[line].withUnsafeBufferPointer(scan) }
                if state != before { block.changes.append((line + 1, state)) }
            }
            remaining -= block.events.count
            result.blocks.append(block)
        }
        if yaml { return result }
        var stack = [(Int, UInt16)]()
        for block in result.blocks {
            if Task.isCancelled { return nil }
            if block.overflow { stack.removeAll(); continue }
            for event in block.events {
                if event.opens {
                    let node = Node(start: event.position, parent: Int32(stack.last?.0 ?? -1))
                    stack.append((result.nodes.count, event.unit))
                    result.nodes.append(node)
                } else if let (index, unit) = stack.popLast() {
                    if unit + 2 == event.unit { result.nodes[index].end = event.position }
                    else { stack.removeAll(keepingCapacity: true) }
                }
            }
        }
        return result
    }

    private func state(_ line: Int) -> State {
        guard line / Self.width < blocks.count else { return State() }
        let block = blocks[line / Self.width]
        return block.changes.last(where: { $0.0 <= line })?.1 ?? block.initial
    }

    func inComment(_ line: Int) -> Bool { state(line).comment }

    private func lowerBound(_ position: UInt64) -> Int {
        var lo = 0, hi = nodes.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if nodes[mid].start < position { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    func fold(_ line: Int) -> Int? {
        if !yaml {
            var i = lowerBound(UInt64(line) << 32)
            while i < nodes.count && nodes[i].start >> 32 == UInt64(line) {
                if nodes[i].end != 0 { return Self.unpack(nodes[i].end).line }
                i += 1
            }
            return nil
        }
        let first = line / Self.width
        guard first < blocks.count else { return nil }
        let own = blocks[first].indents[line % Self.width]
        guard own != .max else { return nil }
        var last: Int?
        for i in first..<blocks.count {
            let block = blocks[i]
            if i != first && block.minimum > own {
                if block.lastContent >= 0 { last = block.lastContent }
                continue
            }
            let from = i == first ? line % Self.width + 1 : 0
            for j in from..<block.indents.count {
                let indent = block.indents[j]
                if indent <= own { return last }
                if indent != .max { last = i * Self.width + j }
            }
        }
        return last
    }

    /// Innermost first, with both delimiter positions inclusive.
    func pairs(at p: Pos, lines: TextLines) -> [(Pos, Pos)] {
        guard !yaml, lines.indices.contains(p.line) else { return [] }
        var result = [(Pos, Pos)](), stack = [(Int, UInt16)]()
        var comment = inComment(p.line), overflow = false
        lines[p.line].withUnsafeBufferPointer { row in
            Self.json(row, comment: &comment) { col, unit in
                if unit == 91 || unit == 123 {
                    if stack.count == 16384 { overflow = true }
                    if !overflow && (col <= p.col || !stack.isEmpty) { stack.append((col, unit)) }
                } else if !overflow, let (open, kind) = stack.popLast() {
                    if kind + 2 != unit { stack.removeAll(); return }
                    if open <= p.col && p.col <= col { result.append((Pos(p.line, open), Pos(p.line, col))) }
                }
            }
        }
        let position = Self.pack(p)
        var i = lowerBound(position + 1) - 1
        while i >= 0 {
            let node = nodes[i]
            if node.end >= position { result.append((Self.unpack(node.start), Self.unpack(node.end))) }
            i = Int(node.parent)
        }
        return result
    }

    private static func json<T: FixedWidthInteger>(_ row: UnsafeBufferPointer<T>, comment: inout Bool,
                                                    emit: (Int, UInt16) -> Void) {
        var i = 0
        while i < row.count {
            if comment {
                while i + 1 < row.count && !(row[i] == 42 && row[i + 1] == 47) { i += 1 }
                guard i + 1 < row.count else { return }
                i += 2
                comment = false
                continue
            }
            let c = row[i]
            i += 1
            if c == 34 {
                while i < row.count {
                    let unit = row[i]
                    i += 1
                    if unit == 34 { break }
                    if unit == 92 { i += 1 }
                }
            } else if c == 47 && i < row.count {
                if row[i] == 47 { return }
                if row[i] == 42 { i += 1; comment = true }
            } else if c == 91 || c == 93 || c == 123 || c == 125 {
                emit(i - 1, UInt16(truncatingIfNeeded: c))
            }
        }
    }

    func colorYAML(_ line: Int, text: [UInt16], colors: UnsafeMutablePointer<UInt8>) {
        var carry = state(line)
        _ = text.withUnsafeBufferPointer { Self.yamlLine($0, &carry, colors) }
    }

    /// The indexer only needs indentation and the state carried across rows.
    /// Key and scalar colours are computed when a row is displayed.
    private static func yamlLine<T: FixedWidthInteger>(_ row: UnsafeBufferPointer<T>, _ state: inout State,
                                                        _ colors: UnsafeMutablePointer<UInt8>?) -> UInt16 {
        let n = row.count
        func at(_ i: Int) -> UInt16 { i < n ? UInt16(truncatingIfNeeded: row[i]) : 0 }
        func paint(_ start: Int, _ end: Int, _ kind: Kind) {
            colors?.advanced(by: start).update(repeating: kind.rawValue, count: end - start)
        }
        var i = 0
        while i < n && at(i) <= 32 { i += 1 }
        guard i < n else { return .max }
        let indent = UInt16(min(i, 65534))
        if state.scalarIndent >= 0 {
            if i > state.scalarIndent { paint(i, n, .string); return indent }
            state.scalarIndent = -1
        }
        let comment = state.quote == 0 && at(i) == 35
        var token = i, keyStart = i
        func scalar(_ end: Int) {
            guard colors != nil, end > token else { return }
            var last = end
            while last > token && at(last - 1) <= 32 { last -= 1 }
            guard last > token else { return }
            let c = at(token)
            if c == 38 || c == 42 || c == 33 || c == 37 { paint(token, last, .meta) }
            else if c == 126 || (last - token <= 5 && [70, 78, 84, 102, 110, 116].contains(c)) {
                let word = String(decoding: row[token..<last].map { UInt8(truncatingIfNeeded: $0) }, as: UTF8.self)
                if ["true", "false", "null", "~"].contains(word.lowercased()) { paint(token, last, .keyword) }
            } else if (48...57).contains(c) || c == 45 || c == 43 || c == 46 {
                var j = token
                while j < last && ((48...57).contains(at(j)) || [45, 43, 46, 69, 101, 95].contains(at(j))) { j += 1 }
                if j == last && (token..<last).contains(where: { (48...57).contains(at($0)) }) { paint(token, last, .number) }
            }
        }
        while i < n {
            let c = at(i)
            if state.quote != 0 || ((c == 39 || c == 34) && i == token) {
                let start = i
                if state.quote == 0 { state.quote = c; i += 1 }
                while i < n {
                    let unit = at(i)
                    i += 1
                    if unit == 92 && state.quote == 34 && i < n { i += 1 }
                    else if unit == state.quote {
                        if unit == 39 && at(i) == 39 { i += 1 }
                        else { state.quote = 0; break }
                    }
                }
                paint(start, i, .string)
                token = i
            } else if c == 35 && (i == 0 || at(i - 1) <= 32) {
                scalar(i)
                paint(i, n, .comment)
                break
            } else if c == 58 && (at(i + 1) <= 32 || [91, 123, 93, 125, 44].contains(at(i + 1))) {
                paint(keyStart, i, .yamlKey)
                paint(i, i + 1, .punct)
                i += 1
                token = i; keyStart = i
            } else if i == token && (c == 124 || c == 62) &&
                        (at(i + 1) <= 32 || at(i + 1) == 45 || at(i + 1) == 43 || (49...57).contains(at(i + 1))) {
                state.scalarIndent = Int(indent)
                paint(i, n, .meta)
                break
            } else if c == 91 || c == 93 || c == 123 || c == 125 || c == 44 || (i == token && c == 45 && at(i + 1) <= 32) {
                scalar(i)
                paint(i, i + 1, .punct)
                i += 1
                token = i; keyStart = i
            } else if c <= 32 && token == i {
                if keyStart == i { keyStart += 1 }
                i += 1
                token = i
            } else { i += 1 }
        }
        if i >= n { scalar(n) }
        return comment ? .max : indent
    }
}
