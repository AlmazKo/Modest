struct Fold: Equatable {
    var head: Int, last: Int
    var automatic = false
}

/// Scans a snapshot of the lines. The view owns the active folds and caches results between edits.
@MainActor struct FoldScanner {
    let lines: TextLines
    let highlighter: Highlighter

    private static let scanLimit = 20_000
    private static let initialCommentLimit = 50_000
    private static let initialImportLimit = 400
    private static let importWords: [[UInt16]] = ["import", "from", "#include", "#import", "use", "using"].map { Array($0.utf16) }

    /// The last line of the block that `line` opens, or nil when it opens none. In Markdown a block is a
    /// fenced code block, a heading's section or a paragraph of several lines; elsewhere it is what is
    /// indented deeper than the line — which leaves a closing brace on its own line in sight.
    func end(_ line: Int) -> Int? {
        if case .light = highlighter.language { return highlighter.lightFold(line) }
        let n = lines.count
        func blank(_ i: Int) -> Bool { indentWidth(lines[i]) == lines[i].count }
        guard line < n, !blank(line) else { return nil }
        let limit = min(n, line + Self.scanLimit)
        func trimmed(_ last: Int) -> Int? {
            var last = last
            while last > line && blank(last) { last -= 1 }
            return last > line ? last : nil
        }
        if highlighter.language == .markdown {
            let l = lines[line], w = indentWidth(l)
            func fence(_ i: Int) -> Bool { let l = lines[i], w = indentWidth(l); return w + 2 < l.count && (l[w] == 96 || l[w] == 126) && l[w + 1] == l[w] && l[w + 2] == l[w] }
            func level(_ i: Int) -> Int { var k = 0; let l = lines[i]; while k < l.count && l[k] == 35 { k += 1 }; return k > 0 && k <= 6 && (k == l.count || l[k] == 32) ? k : 0 }
            let inside = highlighter.isCodeBlock(line, lines)
            if fence(line) {
                // A closing fence opens nothing: the line before it is code.
                if line > 0 && highlighter.isCodeBlock(line - 1, lines) && !fence(line - 1) { return nil }
                var i = line + 1
                while i < limit && !fence(i) { i += 1 }
                return i < n && i > line ? i : nil
            }
            if inside { return nil }
            let own = level(line)
            if own > 0 {
                var i = line + 1
                while i < limit { if !highlighter.isCodeBlock(i, lines), level(i) > 0, level(i) <= own { break }; i += 1 }
                return trimmed(i - 1)
            }
            // A paragraph: from its first line to the last one before a blank line, a heading or a fence.
            guard line == 0 || blank(line - 1) || level(line - 1) > 0, w < l.count else { return nil }
            var i = line + 1
            while i < limit && !blank(i) && level(i) == 0 && !fence(i) { i += 1 }
            return i - 1 > line ? i - 1 : nil
        }
        let own = indentWidth(lines[line])
        if let last = importsEnd(line) { return last }
        let comment = commentEnd(line)
        if comment.isComment, comment.end != nil || comment.inside { return comment.end }
        var i = line + 1
        while i < limit && blank(i) { i += 1 }
        guard i < limit, indentWidth(lines[i]) > own else { return nil }
        var last = i
        while i < limit { if !blank(i) { if indentWidth(lines[i]) <= own { break }; last = i }; i += 1 }
        return last
    }

    /// The imports at the top of a file fold as one block from the first of them, as in IDEA: the run of
    /// import lines, the blank lines between its groups, and the lines of an import written over several.
    private func importsEnd(_ line: Int) -> Int? {
        let n = lines.count
        guard case .code = highlighter.language, line < n, !lines[line].isEmpty, indentWidth(lines[line]) == 0 else { return nil }
        func blank(_ i: Int) -> Bool { indentWidth(lines[i]) == lines[i].count }
        func imports(_ i: Int) -> Bool {
            let l = lines[i]
            return Self.importWords.contains { w in l.count > w.count && l.starts(with: w) && (l[w.count] == 32 || l[w.count] == 9 || l[w.count] == 34 || l[w.count] == 60) }
        }
        func continues(_ i: Int) -> Bool { let l = lines[i], w = indentWidth(l); return w > 0 || l[0] == 125 || l[0] == 41 }
        guard imports(line) else { return nil }
        var before = line - 1
        while before >= 0 && (blank(before) || continues(before)) { before -= 1 }
        guard before < 0 || !imports(before) else { return nil }
        var last = line, i = line + 1
        let limit = min(n, line + Self.scanLimit)
        while i < limit { if !blank(i) { guard imports(i) || continues(i) else { break }; last = i }; i += 1 }
        return last > line ? last : nil
    }

    /// A comment of several lines folds from its first: a block comment to the line that closes it, a run of
    /// line comments to its last. `inside`: the line is a later line of such a run, and opens nothing itself.
    private func commentEnd(_ line: Int) -> (isComment: Bool, inside: Bool, end: Int?) {
        let n = lines.count
        guard case .code(let code) = highlighter.language, line < n else { return (false, false, nil) }
        func begins(_ i: Int, _ mark: [UInt16]) -> Bool {
            let l = lines[i], w = indentWidth(l)
            return l.count >= w + mark.count && l[w..<(w + mark.count)].elementsEqual(mark)
        }
        func has(_ l: [UInt16], _ mark: [UInt16], from: Int) -> Bool {
            guard l.count >= from + mark.count else { return false }
            return (from...(l.count - mark.count)).contains { l[$0..<($0 + mark.count)].elementsEqual(mark) }
        }
        let limit = min(n, line + Self.scanLimit)
        if let block = code.blockComment {
            let open = Array(block.open.utf16), close = Array(block.close.utf16)
            if begins(line, open) {
                if has(lines[line], close, from: indentWidth(lines[line]) + open.count) { return (true, false, nil) }
                var i = line + 1
                while i < limit { if has(lines[i], close, from: 0) { return (true, false, i) }; i += 1 }
                return (true, false, nil)
            }
        }
        if let mark = code.lineComment.map({ Array($0.utf16) }), begins(line, mark) {
            if line > 0, begins(line - 1, mark) { return (true, true, nil) }
            var last = line
            while last + 1 < limit, begins(last + 1, mark) { last += 1 }
            return (true, false, last > line ? last : nil)
        }
        return (false, false, nil)
    }

    /// What a file opens folded, as IDEA's "fold by default": its imports, and its comments of several lines
    /// when that is asked for. Only what stands there when the file is read; what is typed later stays open.
    func defaults(imports: Bool, comments: Bool) -> [Fold] {
        guard case .code = highlighter.language else { return [] }
        var folds = [Fold]()
        if imports {
            for line in 0..<min(lines.count, Self.initialImportLimit) {
                if let last = importsEnd(line) {
                    folds.append(Fold(head: line, last: last))
                    break
                }
            }
        }
        if comments {
            var i = 0
            while i < min(lines.count, Self.initialCommentLimit) {
                if let last = commentEnd(i).end { folds.append(Fold(head: i, last: last)); i = last + 1 } else { i += 1 }
            }
        }
        return folds
    }
}
