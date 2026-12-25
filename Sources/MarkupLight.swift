import Foundation

/// A lexical index for large markup files. Colours are produced only for displayed text.
/// ASCII UTF-8 rows can be scanned directly without filling the UTF-16 line cache.
struct MarkupLight: Sendable {
    static let threshold = 4 << 20
    private static let stride = 256

    private enum Mode: UInt8 { case text, tag, comment, cdata, instruction, declaration, raw }
    private struct State: Equatable, Sendable {
        var mode = Mode.text
        var name: UInt64 = 0
        var start = 0
        var closing = false
        var quote: UInt16 = 0
        var depth = 0
        var value = false
    }
    private struct Event: Sendable {
        let name: UInt64
        let line: Int
        let closing: Bool
    }
    private struct Block: Sendable {
        let initial: State
        var changes = [(Int, State)]()
        var events = [Event]()
        var overflow = false
        var end: State { changes.last?.1 ?? initial }

        mutating func record(_ event: Event) {
            guard !overflow else { return }
            // Inline elements are common in datasets and cannot be folded.
            if event.closing, let last = events.last, !last.closing,
               last.line == event.line, last.name == event.name {
                events.removeLast()
            } else if events.count < 8192 {
                events.append(event)
            } else {
                // A minified or malformed line can contain millions of unclosed tags.
                events.removeAll()
                overflow = true
            }
        }
    }

    private let html: Bool
    private var blocks = [Block]()
    private(set) var folds = [Int: Int]()

    init(html: Bool) { self.html = html }

    static func colorXML(_ units: [UInt16], into colors: UnsafeMutablePointer<UInt8>) {
        var state = State()
        units.withUnsafeBufferPointer { MarkupLight(html: false).lex($0, 0, &state, colors) { _ in } }
    }

    /// Rescan changed blocks until the incoming lexer state matches again.
    /// A line insertion or deletion shifts subsequent block boundaries.
    func updated(_ lines: TextLines, from first: Int, through last: Int) -> Self? {
        var result = Self(html: html)
        var state = State()
        var eventBudget = 1_000_000
        for start in Swift.stride(from: 0, to: lines.count, by: Self.stride) {
            if Task.isCancelled { return nil }
            let end = min(start + Self.stride, lines.count), i = start / Self.stride
            if (end <= first || start > last), i < blocks.count, blocks[i].initial == state,
               !blocks[i].overflow, blocks[i].events.count <= eventBudget {
                eventBudget -= blocks[i].events.count
                result.blocks.append(blocks[i])
                state = blocks[i].end
                continue
            }
            var block = Block(initial: state)
            for line in start..<end {
                let before = state
                scan(line, lines, &state) { block.record($0) }
                if state != before { block.changes.append((line + 1, state)) }
            }
            if block.events.count > eventBudget {
                block.events.removeAll()
                block.overflow = true
            }
            eventBudget -= block.events.count
            result.blocks.append(block)
        }
        var stack = [Event]()
        for block in result.blocks {
            if Task.isCancelled { return nil }
            if block.overflow { stack.removeAll(keepingCapacity: true); continue }
            for event in block.events {
                if !event.closing { stack.append(event); continue }
                guard let open = stack.popLast() else { continue }
                guard open.name == event.name else { stack.removeAll(keepingCapacity: true); continue }
                if open.line < event.line { result.folds[open.line] = event.line }
            }
        }
        return result
    }

    private func scan(_ line: Int, _ lines: TextLines, _ state: inout State, emit: (Event) -> Void) {
        if lines.indexed, lines.withBytes(line, { bytes in
            guard bytes.count == lines.length(line) else { return false }
            lex(bytes.bindMemory(to: UInt8.self), line, &state, nil, emit)
            return true
        }) == true { return }
        lines[line].withUnsafeBufferPointer { lex($0, line, &state, nil, emit) }
    }

    func color(_ line: Int, _ text: [UInt16], _ lines: TextLines, validThrough: Int, into colors: UnsafeMutablePointer<UInt8>) {
        var state = State()
        let b = line / Self.stride
        if line <= validThrough && b < blocks.count {
            let block = blocks[b]
            state = block.changes.last(where: { $0.0 <= line })?.1 ?? block.initial
        } else {
            // Bound first-frame work before the background index arrives.
            var budget = 32_768
            var start = line
            while start > 0 && line - start < Self.stride && lines.length(start - 1) < budget {
                start -= 1
                budget -= lines.length(start)
            }
            for i in start..<line { scan(i, lines, &state) { _ in } }
        }
        text.withUnsafeBufferPointer { lex($0, line, &state, colors) { _ in } }
    }

    // Hash only for matching fold candidates. No name strings are retained.
    private static func key(_ name: String) -> UInt64 {
        name.utf16.reduce(0) { $0 &* 131 &+ UInt64($1) }
    }
    private static let voids = Set(["area", "base", "br", "col", "embed", "hr", "img", "input",
                                   "link", "meta", "param", "source", "track", "wbr"].map(key))
    private static let raw = Set(["script", "style", "textarea", "title"].map(key))

    private func lex<T: FixedWidthInteger>(_ text: UnsafeBufferPointer<T>, _ line: Int, _ state: inout State,
                                           _ colors: UnsafeMutablePointer<UInt8>?, _ emit: (Event) -> Void) {
        let n = text.count
        var i = 0
        @inline(__always) func at(_ j: Int) -> UInt16 { j < n ? UInt16(truncatingIfNeeded: text[j]) : 0 }
        func paint(_ from: Int, _ end: Int, _ kind: Kind) {
            colors?.advanced(by: from).update(repeating: kind.rawValue, count: end - from)
        }
        func matches(_ literal: StaticString) -> Bool {
            guard i + literal.utf8CodeUnitCount <= n else { return false }
            for j in 0..<literal.utf8CodeUnitCount where at(i + j) != literal.utf8Start[j] { return false }
            return true
        }
        func nameEnd(_ start: Int) -> (Int, UInt64) {
            var j = start, hash: UInt64 = 0
            while j < n {
                let c = at(j)
                if c <= 32 || c == 47 || c == 62 || c == 60 || c == 61 || c == 34 || c == 39 { break }
                let unit = html && (65...90).contains(c) ? c + 32 : c
                hash = hash &* 131 &+ UInt64(unit)
                j += 1
            }
            return (j, hash)
        }
        while i < n {
            let start = i, c = at(i)
            switch state.mode {
            case .comment, .cdata, .instruction:
                let mode = state.mode
                let terminator: StaticString = mode == .comment ? "-->" : mode == .cdata ? "]]>" : "?>"
                while i < n && !matches(terminator) { i += 1 }
                if i < n {
                    i += terminator.utf8CodeUnitCount
                    emit(Event(name: 0, line: line, closing: true))
                    state = State()
                }
                paint(start, i, mode == .comment ? .comment : mode == .cdata ? .string : .meta)
            case .declaration:
                while i < n {
                    let unit = at(i)
                    i += 1
                    if state.quote != 0 { if unit == state.quote { state.quote = 0 } }
                    else if unit == 34 || unit == 39 { state.quote = unit }
                    else if unit == 91 { state.depth += 1 }
                    else if unit == 93 { state.depth = max(0, state.depth - 1) }
                    else if unit == 62 && state.depth == 0 { state = State(); break }
                }
                paint(start, i, .meta)
            case .text, .raw:
                guard c == 60 else {
                    if c == 38 && state.mode == .text {
                        var j = i + 1
                        while j < n && j - i <= 64 && at(j) > 32 && at(j) != 59 && at(j) != 60 && at(j) != 38 { j += 1 }
                        if j > i + 1 && at(j) == 59 { paint(i, j + 1, .constant); i = j + 1; continue }
                    }
                    i += 1
                    continue
                }
                let closing = at(i + 1) == 47
                if state.mode == .raw && !closing { i += 1; continue }
                if !closing && (at(i + 1) == 33 || at(i + 1) == 63) {
                    if matches("<!--") { state.mode = .comment; i += 4 }
                    else if matches("<![CDATA[") { state.mode = .cdata; i += 9 }
                    else if matches("<?") { state.mode = .instruction; i += 2 }
                    else { state.mode = .declaration; i += 2 }
                    if state.mode != .declaration { emit(Event(name: 0, line: line, closing: false)) }
                    paint(start, i, state.mode == .comment ? .comment : state.mode == .cdata ? .string : .meta)
                    continue
                }
                let nameStart = i + (closing ? 2 : 1)
                let (end, name) = nameEnd(nameStart)
                guard end > nameStart, state.mode != .raw || state.name == name else { i += 1; continue }
                state = State(mode: .tag, name: name, start: line, closing: closing)
                paint(i, nameStart, .punct)
                paint(nameStart, end, .keyword)
                i = end
            case .tag:
                if state.quote != 0 || c == 34 || c == 39 {
                    if state.quote == 0 { state.quote = c; i += 1 }
                    while i < n && at(i) != state.quote { i += 1 }
                    if i < n { i += 1; state.quote = 0 }
                    state.value = false
                    paint(start, i, .string)
                } else if c == 62 || (c == 47 && at(i + 1) == 62) {
                    let element = state
                    state = State()
                    if c == 62 && !(html && Self.voids.contains(element.name)) {
                        emit(Event(name: element.name, line: element.closing ? line : element.start, closing: element.closing))
                        if html && !element.closing && Self.raw.contains(element.name) {
                            state = State(mode: .raw, name: element.name)
                        }
                    }
                    i += c == 62 ? 1 : 2
                    paint(start, i, .punct)
                } else if c == 61 {
                    state.value = true
                    i += 1
                    paint(start, i, .punct)
                } else if c <= 32 { i += 1 }
                else if c == 60 { state = State() }
                else {
                    if state.value {
                        while i < n && at(i) > 32 && at(i) != 62 && !(at(i) == 47 && at(i + 1) == 62) { i += 1 }
                    } else { i = max(i + 1, nameEnd(i).0) }
                    paint(start, i, state.value ? .string : .meta)
                    state.value = false
                }
            }
        }
    }
}
