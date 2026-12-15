import Foundation

enum SearchScope {
    static func adjust(_ scope: (Pos, Pos), start: Pos, oldEnd: Pos, newEnd: Pos) -> (Pos, Pos) {
        let (lo, hi) = scope
        // Keep the left edge before inserted text and the right edge after it, including on undo.
        func shifted(_ p: Pos) -> Pos {
            if p.line == oldEnd.line { return Pos(newEnd.line, newEnd.col + p.col - oldEnd.col) }
            return Pos(p.line + newEnd.line - oldEnd.line, p.col)
        }
        let left = lo <= start ? lo : lo < oldEnd ? start : shifted(lo)
        let right = hi < start ? hi : hi <= oldEnd ? newEnd : shifted(hi)
        return (left, right)
    }
}

struct Replacement {
    let start: Pos
    let end: Pos
    let text: [UInt16]
}

extension Searcher {
    /// One edit from the first match to the last, so a single undo brings everything back.
    func replacement(in buffer: TextBuffer, targets: ArraySlice<Match>, scope: (Pos, Pos)?,
                     template: String) -> Replacement? {
        guard let first = targets.first, let last = targets.last else { return nil }
        let (start, end) = scope ?? (Pos(0, 0), buffer.end)
        let capped = targets.count == Searcher.limit
        let literal = Array(template.utf16)
        let begin = Pos(first.line, first.start)
        var cursor = begin
        var out = [UInt16]()
        var i = targets.startIndex
        for line in first.line...(capped ? end.line : last.line) {
            // The highlight list may stop mid-line. Stream that line and the rest of the
            // original scope without storing more matches or searching inserted text.
            let overflow = capped && line >= last.line
            guard overflow || (i < targets.endIndex && targets[i].line == line) else { continue }
            let l = buffer.lines[line]
            func append(_ range: Range<Int>, _ value: [UInt16]) {
                if cursor.line == line {
                    out += l[cursor.col..<range.lowerBound]
                } else {
                    out += buffer.text(cursor, Pos(line, range.lowerBound))
                }
                out += value
                cursor = Pos(line, range.upperBound)
            }
            if overflow || query.regex {
                let lo = start.line == line ? start.col : 0
                let hi = end.line == line ? end.col : l.count
                replacements(in: l, range: lo..<hi, template: template) { range, value in
                    if !overflow {
                        guard range.lowerBound >= targets[i].start else { return true }
                        guard range == targets[i].start..<targets[i].end else { return false }
                        i += 1
                    }
                    append(range, value)
                    return overflow || (i < targets.endIndex && targets[i].line == line)
                }
                if !overflow && i < targets.endIndex && targets[i].line == line { return nil }
            } else {
                while i < targets.endIndex && targets[i].line == line {
                    append(targets[i].start..<targets[i].end, literal)
                    i += 1
                }
            }
        }
        return Replacement(start: begin, end: cursor, text: out)
    }
}
