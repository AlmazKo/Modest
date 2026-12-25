/// Per-line state for lexical highlighting. Stateless formats only scan visible text.
struct LineLexer: Sendable {
    private struct State: Equatable {
        enum Mode { case code, comment, doubleQuote, singleQuote, lineComment }
        enum Attribute { case none, brackets, beforeLayout, layoutName, layoutValue }
        var mode = Mode.code
        var tripleQuote: UInt16 = 0
        var attribute = Attribute.none

        // Layout names are ordinary identifiers outside layout(...). Values can
        // contain nested expressions, and the argument list can span several lines.
        var depth: UInt8 = 0

        mutating func layoutPunctuation(_ c: UInt16) {
            if attribute == .beforeLayout {
                attribute = c == 40 ? .layoutName : .none
                depth = c == 40 ? 1 : 0
                return
            }
            switch c {
            case 40: if depth < .max { depth += 1 }
            case 41:
                if depth > 0 { depth -= 1 }
                if depth == 0 { attribute = .none }
            case 44 where depth == 1: attribute = .layoutName
            case 61: attribute = .layoutValue
            case 59, 123, 125: attribute = .none; depth = 0
            default: break
            }
        }
    }

    let language: LexicalLanguage
    private var starts = [State]()

    init(_ language: LexicalLanguage) { self.language = language }

    /// Cache only the state entering each line. An edit inside a comment can change the
    /// colour of distant rows, but ordinary typing stops at the next unchanged boundary.
    func updated(_ lines: TextLines, from first: Int, through last: Int) -> Self? {
        guard language.needsIndex else { return self }
        var copy = self
        let first = min(first, starts.count, lines.count)
        var state = starts.indices.contains(first) ? starts[first] : State()
        if copy.starts.count != lines.count {
            copy.starts = Array(starts.prefix(first))
            copy.starts.reserveCapacity(lines.count)
        }
        for row in first..<lines.count {
            if Task.isCancelled { return nil }
            if row < copy.starts.count {
                if row > last && copy.starts[row] == state { break }
                copy.starts[row] = state
            } else {
                copy.starts.append(state)
            }
            scan(lines[row], &state, nil)
        }
        return copy
    }

    func color(_ row: Int, _ text: [UInt16], validThrough: Int, into colors: UnsafeMutablePointer<UInt8>) {
        var state = row <= validThrough && starts.indices.contains(row) ? starts[row] : State()
        scan(text, &state, colors)
    }

    private func scan(_ text: [UInt16], _ state: inout State, _ colors: UnsafeMutablePointer<UInt8>?) {
        switch language {
        case .usda: Self.usda(text, quote: &state.tripleQuote, colors: colors); return
        case .mtl: if let colors { Self.material(text, colors) }; return
        case .gitignore: if let colors { Self.ignore(text, colors) }; return
        default: break
        }
        let n = text.count
        func at(_ i: Int) -> UInt16 { i < n ? text[i] : 0 }
        func letter(_ c: UInt16) -> Bool { c == 95 || (97...122).contains(c | 32) || c >= 128 }
        func digit(_ c: UInt16) -> Bool { (48...57).contains(c) }
        func spaces(_ i: Int) -> Int {
            var j = i
            while j < n && text[j] <= 32 { j += 1 }
            return j
        }
        var i = 0, previous: UInt16 = 0
        while i < n {
            let start = i, c = text[i], next = at(i + 1)
            var kind = Kind.plain
            if state.mode == .code {
                if c <= 32 { i += 1; continue }
                if c == 47 && next == 47 { state.mode = .lineComment }
                else if c == 47 && next == 42 { state.mode = .comment; i += 2 }
                else if c == 34 || c == 39 { state.mode = c == 34 ? .doubleQuote : .singleQuote; i += 1 }
                else if language.attributes == .doubleBrackets {
                    if c == 91 && next == 91 { state.attribute = .brackets; i += 2; continue }
                    if c == 93 && next == 93 { state.attribute = .none; i += 2; continue }
                } else if state.attribute != .none {
                    state.layoutPunctuation(c)
                }
            }
            switch state.mode {
            case .lineComment:
                kind = .comment
                i = n
            case .comment:
                kind = .comment
                while i < n {
                    if text[i] == 42 && at(i + 1) == 47 { state.mode = .code; i += 2; break }
                    i += 1
                }
            case .singleQuote, .doubleQuote:
                kind = .string
                let quote: UInt16 = state.mode == .doubleQuote ? 34 : 39
                while i < n {
                    let unit = text[i]
                    i += 1
                    if unit == quote { state.mode = .code; break }
                    if unit == 92 && i < n { i += 1 }
                }
            case .code:
                i += 1
                if c == 35 && previous == 0 {
                    i = spaces(i)
                    let directive = i
                    while letter(at(i)) { i += 1 }
                    kind = .meta
                    if text[directive..<i].elementsEqual("include".utf16), at(spaces(i)) == 60 {
                        colors?.advanced(by: start).update(repeating: kind.rawValue, count: i - start)
                        i = spaces(i)
                        let path = i
                        while i < n && text[i] != 62 { i += 1 }
                        if i < n { i += 1 }
                        colors?.advanced(by: path).update(repeating: Kind.string.rawValue, count: i - path)
                        previous = 62
                        continue
                    }
                } else if letter(c) {
                    while letter(at(i)) || digit(at(i)) { i += 1 }
                    if language.attributes == .layout && c == 108 && previous != 46 && text[start..<i].elementsEqual("layout".utf16) {
                        state.attribute = .beforeLayout
                    }
                    if colors != nil {
                        if state.attribute == .brackets || state.attribute == .layoutName {
                            kind = .meta
                        } else {
                            let name = String(decoding: text[start..<i], as: UTF16.self)
                            kind = language.word(name, call: at(spaces(i)) == 40, previous: previous)
                        }
                    }
                } else if digit(c) || (c == 46 && digit(next)) {
                    kind = .number
                    let hex = c == 48 && (next | 32) == 120
                    while i < n {
                        let unit = text[i]
                        if digit(unit) || letter(unit) || unit == 46 { i += 1 }
                        else if (unit == 43 || unit == 45) && (text[i - 1] | 32) == (hex ? 112 : 101) { i += 1 }
                        else { break }
                    }
                }
                previous = c
            }
            if kind != .plain { colors?.advanced(by: start).update(repeating: kind.rawValue, count: i - start) }
        }
        if state.mode != .comment && text.last != 92 { state.mode = .code }
    }
}
