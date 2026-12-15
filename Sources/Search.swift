import Foundation

struct Match: Equatable {
    var line: Int, start: Int, end: Int
}

struct SearchQuery: Equatable {
    var text = ""
    var matchCase = false
    var words = false
    var regex = false
}

func isWordUnit(_ c: UInt16) -> Bool {
    c == 95 || c > 127 || (c >= 48 && c <= 57) || ((c | 0x20) >= 97 && (c | 0x20) <= 122)
}

/// Lower-case form of every UTF-16 unit that lower-cases to a single unit (ASCII, Cyrillic, …); built on first use.
private let foldTable: [UInt16] = {
    var t = [UInt16](repeating: 0, count: 65536)
    for i in 0..<65536 {
        t[i] = UInt16(i)
        guard i >= 128, !(0xD800...0xDFFF).contains(i), let scalar = Unicode.Scalar(i) else {
            if i >= 65 && i <= 90 { t[i] = UInt16(i + 32) }
            continue
        }
        let lower = scalar.properties.lowercaseMapping.utf16
        if lower.count == 1 { t[i] = lower.first! }
    }
    return t
}()

// A non-ASCII scalar can fold to ASCII (e.g. the Kelvin sign). Only rows containing
// a possible lead byte of such a scalar need the UTF-16 search for an ASCII query.
private let foldExceptions: [(unit: UInt16, lead: UInt8)] = foldTable.indices.dropFirst(128).compactMap { i in
    guard foldTable[i] < 128, let scalar = Unicode.Scalar(i) else { return nil }
    return (foldTable[i], String(scalar).utf8.first!)
}

/// One compiled query. Matches never span lines: plain text is scanned as UTF-16, a regex runs per line.
final class Searcher: Sendable {
    static let limit = 100_000

    let query: SearchQuery
    let isValid: Bool
    private let needle: [UInt16]
    private let regex: NSRegularExpression?

    init(_ q: SearchQuery) {
        query = q
        if q.regex {
            let pattern = q.words ? "\\b(?:\(q.text))\\b" : q.text
            regex = try? NSRegularExpression(pattern: pattern, options: q.matchCase ? [] : [.caseInsensitive])
            needle = []
            isValid = regex != nil
        } else {
            regex = nil
            let units = Array(q.text.utf16)
            needle = q.matchCase ? units : units.map { foldTable[Int($0)] }
            isValid = true
        }
    }

    func search(_ lines: TextLines, from: Pos, to: Pos, progress: Progress? = nil) -> [Match] {
        var out = [Match]()
        guard isValid, from.line <= to.line, to.line < lines.count else { return out }
        let bytes = lines.indexed && !needle.isEmpty && needle.allSatisfy { $0 < 128 }
        let exceptions = bytes && !query.matchCase ? foldExceptions.filter { needle.contains($0.unit) } : []
        let skip = bytes ? skipTable() : []
        // A non-ASCII literal cannot match ASCII-only rows, even after folding.
        let needsUnicode = lines.indexed && needle.contains { $0 >= 128 }
        for line in from.line...to.line {
            if line & 63 == 0, progress?.isCancelled == true { return [] }
            if needsUnicode, lines.withBytes(line, { $0.count == lines.length(line) }) == true { continue }
            if bytes, (line != from.line || from.col == 0), (line != to.line || to.col >= lines.length(line)),
               lines.withBytes(line, { p in
                   // Byte neighbours determine word boundaries only on entirely ASCII rows.
                   let units = lines.length(line)
                   if p.count != units {
                       if query.words { return false }
                       for e in exceptions where memchr(p.baseAddress!, Int32(e.lead), p.count) != nil { return false }
                   }
                   scanBytes(p, skip, line, units, &out)
                   return true
               }) == true {
                if out.count >= Self.limit { break }
                continue
            }
            let l = lines[line]
            let lo = line == from.line ? min(from.col, l.count) : 0
            let hi = line == to.line ? min(to.col, l.count) : l.count
            if hi - lo < max(needle.count, 1) && regex == nil { continue }
            if let regex {
                scan(regex, l, lo, hi, line, &out)
            } else {
                scan(l, lo, hi) { a, b in
                    out.append(Match(line: line, start: a, end: b))
                    return out.count < Self.limit
                }
            }
            if out.count >= Searcher.limit { break }
        }
        return out
    }

    /// Boyer-Moore-Horspool on the original UTF-8. The ASCII needle cannot match inside a scalar.
    private func skipTable() -> [Int] {
        let n = needle.count
        var skip = [Int](repeating: n, count: 256)
        for i in 0..<(n - 1) {
            let c = Int(needle[i])
            skip[c] = n - i - 1
            if !query.matchCase && (97...122).contains(c) { skip[c - 32] = skip[c] }
        }
        return skip
    }

    private func scanBytes(_ p: UnsafeRawBufferPointer, _ skip: [Int], _ line: Int, _ units: Int, _ out: inout [Match]) {
        let n = needle.count, fold = !query.matchCase
        var i = n - 1, cursor = 0, col = 0
        // Reject 16 candidate positions together. OR-ing bit 5 can admit
        // punctuation pairs, so every survivor still gets the exact check.
        let mask: UInt8 = fold ? 32 : 0
        let first = UInt8(needle[0]) | mask, last = UInt8(needle[n - 1]) | mask
        var checked = 0
        while i < p.count {
            if n > 1, i >= checked {
                while i + 16 <= p.count {
                    let a = p.loadUnaligned(fromByteOffset: i + 1 - n, as: SIMD16<UInt8>.self)
                    let b = p.loadUnaligned(fromByteOffset: i, as: SIMD16<UInt8>.self)
                    if (((a | mask) ^ first) | ((b | mask) ^ last)).min() == 0 { break }
                    i += 16
                }
                checked = i + 16
                if i >= p.count { return }
            }
            var j = 0
            while j < n {
                let c = p[i - j]
                let lower = fold && (65...90).contains(c) ? c + 32 : c
                if lower != needle[n - 1 - j] { break }
                j += 1
            }
            if j != n { i += skip[Int(p[i])]; continue }
            let start = i + 1 - n
            if query.words {
                if (start > 0 && isWordUnit(UInt16(p[start - 1]))) ||
                    (i + 1 < p.count && isWordUnit(UInt16(p[i + 1]))) {
                    i += 1   // a rejected match may overlap the next whole word
                    continue
                }
            }
            if units == p.count { col = start }
            else {
                // A UTF-8 lead byte contributes one UTF-16 unit, or two for a four-byte scalar.
                while cursor < start {
                    let c = p[cursor]
                    if c & 0xC0 != 0x80 { col += c >= 0xF0 ? 2 : 1 }
                    cursor += 1
                }
            }
            out.append(Match(line: line, start: col, end: col + n))
            if out.count >= Self.limit { return }
            i += n
        }
    }

    private func scan(_ l: [UInt16], _ lo: Int, _ hi: Int, visit: (Int, Int) -> Bool) {
        let n = needle.count
        guard n > 0 else { return }
        let fold = !query.matchCase
        l.withUnsafeBufferPointer { p in
            needle.withUnsafeBufferPointer { nd in
                foldTable.withUnsafeBufferPointer { ft in
                    let first = nd[0]
                    var i = lo
                    while i + n <= hi {
                        if (fold ? ft[Int(p[i])] : p[i]) == first {
                            var k = 1
                            while k < n && (fold ? ft[Int(p[i + k])] : p[i + k]) == nd[k] { k += 1 }
                            if k == n && (!query.words || isWholeWord(p, i, i + n)) {
                                if !visit(i, i + n) { return }
                                i += n
                                continue
                            }
                        }
                        i += 1
                    }
                }
            }
        }
    }

    private func isWholeWord(_ p: UnsafeBufferPointer<UInt16>, _ a: Int, _ b: Int) -> Bool {
        // Match offsets are UTF-16, but a neighbour can be a supplementary letter or emoji.
        func word(at i: Int) -> Bool {
            let c = p[i]
            if c < 128 { return isWordUnit(c) }
            let scalar: Unicode.Scalar
            if let unit = Unicode.Scalar(c) {
                scalar = unit
            } else {
                let lead = CFStringIsSurrogateHighCharacter(c) ? i : i - 1
                guard lead >= 0, lead + 1 < p.count, CFStringIsSurrogateHighCharacter(p[lead]),
                      CFStringIsSurrogateLowCharacter(p[lead + 1]),
                      let pair = Unicode.Scalar(CFStringGetLongCharacterForSurrogatePair(p[lead], p[lead + 1])) else { return false }
                scalar = pair
            }
            if scalar.properties.isAlphabetic || scalar.properties.isJoinControl { return true }
            switch scalar.properties.generalCategory {
            case .decimalNumber, .connectorPunctuation, .nonspacingMark, .spacingMark, .enclosingMark: return true
            default: return false
            }
        }
        return (a == 0 || !word(at: a - 1)) && (b == p.count || !word(at: b))
    }

    private func scan(_ regex: NSRegularExpression, _ l: [UInt16], _ lo: Int, _ hi: Int, _ line: Int, _ out: inout [Match]) {
        let s = NSString(characters: l, length: l.count)
        regex.enumerateMatches(in: s as String, options: [], range: NSRange(location: lo, length: hi - lo)) { r, _, stop in
            if let r, r.range.length > 0 { out.append(Match(line: line, start: r.range.location, end: r.range.location + r.range.length)) }
            if out.count >= Searcher.limit { stop.pointee = true }
        }
    }

    /// Reuse the original search bounds for anchors, lookaround and greedy captures.
    /// Expand all requested matches in one pass over the line.
    func replacements(in line: [UInt16], range: Range<Int>, template: String,
                      visit: (Range<Int>, [UInt16]) -> Bool) {
        guard let regex else {
            let value = Array(template.utf16)
            scan(line, range.lowerBound, range.upperBound) { visit($0..<$1, value) }
            return
        }
        let s = String(decoding: line, as: UTF16.self)
        regex.enumerateMatches(in: s, range: NSRange(range)) { result, _, stop in
            guard let result, result.range.length > 0 else { return }
            let value = regex.replacementString(for: result, in: s, offset: 0, template: template)
            let r = result.range
            if !visit(r.location..<NSMaxRange(r), Array(value.utf16)) { stop.pointee = true }
        }
    }
}
