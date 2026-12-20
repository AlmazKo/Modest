import AppKit

extension CommitDiff {
    /// A pane projects the patch onto one revision. A gap occupies screen space only.
    struct Pane: Sendable {
        let old: Bool
        let lines: TextLines
        let indices: [Int32]
        let marks: [Int: [Range<Int>]]

        func text(from a: Pos, to b: Pos) -> [UInt16] {
            var result = [UInt16]()
            var first = true
            for i in a.line...b.line where indices[i] >= 0 {
                if !first { result.append(10) }
                first = false
                let line = lines[i]
                let start = i == a.line ? a.col : 0
                let end = i == b.line ? b.col : line.count
                result.append(contentsOf: line[start..<end])
            }
            return result
        }
    }

    struct Split: Sendable {
        let left, right: Pane
        let positions: [Int32]
        let breaks: IndexSet

        init(_ patch: CommitDiff) {
            var left = [Int32](), right = [Int32]()
            var positions = [Int32](repeating: 0, count: patch.rows.count)
            var breaks = IndexSet()
            var removed = [Int: [Range<Int>]](), added = [Int: [Range<Int>]]()
            var i = 0
            while i < patch.rows.count {
                if patch.rows[i].breakBefore { breaks.insert(left.count) }
                let kind = patch.rows[i].kind
                guard kind == 45 || kind == 43 else {
                    positions[i] = Int32(left.count)
                    left.append(Int32(i))
                    right.append(Int32(i))
                    i += 1
                    continue
                }
                // A hunk can start with an insertion directly after the previous hunk's deletion.
                let start = i
                while i < patch.rows.count, patch.rows[i].kind == 45, i == start || !patch.rows[i].breakBefore { i += 1 }
                let middle = i
                while i < patch.rows.count, patch.rows[i].kind == 43, i == start || !patch.rows[i].breakBefore { i += 1 }
                let old = start..<middle, new = middle..<i
                let base = left.count
                for k in 0..<max(old.count, new.count) {
                    if k < old.count { positions[start + k] = Int32(base + k) }
                    if k < new.count { positions[middle + k] = Int32(base + k) }
                    left.append(k < old.count ? Int32(start + k) : -1)
                    right.append(k < new.count ? Int32(middle + k) : -1)
                }
                guard !old.isEmpty, !new.isEmpty, i - start <= 100,
                      (start..<i).reduce(0, { $0 + patch.lines.length($1) }) <= 4096 else { continue }
                let parts = WordDiff.fragments(old: patch.lines[old], new: patch.lines[new])
                for (k, ranges) in parts.old.enumerated() where !ranges.isEmpty { removed[base + k] = ranges }
                for (k, ranges) in parts.new.enumerated() where !ranges.isEmpty { added[base + k] = ranges }
            }
            func pane(_ old: Bool, _ indices: [Int32], _ marks: [Int: [Range<Int>]]) -> Pane {
                let lines = TextLines(indices.map { $0 < 0 ? [] : patch.lines[Int($0)] })
                return Pane(old: old, lines: lines, indices: indices, marks: marks)
            }
            self.left = pane(true, left, removed)
            self.right = pane(false, right, added)
            self.positions = positions
            self.breaks = breaks
        }
    }
}

/// Keep Find and the two syntax parsers on the unified patch. Each visible editor owns
/// its selection, but both use the same row heights and scroll position.
@MainActor final class SplitDiff: NSView {
    let left = EditorView(), right = EditorView()
    private let original: EditorView
    private let split: CommitDiff.Split
    private(set) var active: EditorView
    private var syncing = false

    init(_ split: CommitDiff.Split, original: EditorView) {
        self.original = original
        self.split = split
        active = right
        super.init(frame: original.bounds)
        for (view, pane, other) in [(left, split.left, right), (right, split.right, left)] {
            view.showPane(pane, breaks: split.breaks, original: original, peer: other)
            view.contextMenu = original.contextMenu
            view.onCancel = original.onCancel
            view.setAccessibilityLabel(pane.old ? String(localized: .gitBefore) : String(localized: .gitAfter))
            addSubview(view)
        }
        arrange()
        let p = original.place
        active = side(for: p.line)
        active.restore(line: Int(split.positions[p.line]), column: p.column, top: Int(split.positions[p.top]))
        original.focusProxy = active
        original.onHighlight = { [weak self] in self?.left.redraw(); self?.right.redraw() }
        original.onMatchesShown = { [weak self] in self?.showMatches() }
        showMatches()
        syncing = true
        for view in [left, right] {
            view.onCaret = { [weak self, weak view] in
                guard let self, let view, !syncing else { return }
                select(view)
            }
            view.redraw()   // Remember the initial caret before attaching to a window.
        }
        syncing = false
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() { super.layout(); arrange() }

    private func arrange() {
        let width = floor(bounds.width / 2)
        left.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        right.frame = NSRect(x: width, y: 0, width: bounds.width - width, height: bounds.height)
    }

    private func side(for line: Int) -> EditorView {
        let i = Int(split.positions[line])
        if split.right.indices[i] != line { return left }
        if split.left.indices[i] != line { return right }
        return active
    }

    private func unified(_ line: Int) -> Int {
        let a = split.left.indices[line], b = split.right.indices[line]
        return Int((active === left && a >= 0) || b < 0 ? a : b)
    }

    var place: (line: Int, column: Int, top: Int) {
        let p = active.place
        return (unified(p.line), p.column, unified(p.top))
    }

    private func select(_ view: EditorView) {
        syncing = true
        defer { syncing = false }
        if active !== view { active.clearPaneSelection() }
        active = view
        original.focusProxy = view
        let (s, e) = view.selectionRange
        let end = Pos(unified(e.line), e.col)
        original.setPatchSelection(s.line == e.line ? Pos(end.line, s.col) : end, end)
    }

    private func showMatches() {
        syncing = true
        defer { syncing = false }
        var a = [Match](), b = [Match]()
        for m in original.matches {
            let i = Int(split.positions[m.line])
            let match = Match(line: i, start: m.start, end: m.end)
            if split.left.indices[i] == m.line { a.append(match) }
            if split.right.indices[i] == m.line { b.append(match) }
        }
        left.setPaneMatches(a)
        right.setPaneMatches(b)
        let (s, e) = original.selectionRange
        guard s.line == e.line, s != e else { return }
        let view = side(for: s.line), line = Int(split.positions[s.line])
        if active !== view { active.clearPaneSelection() }
        active = view
        original.focusProxy = view
        view.setPatchSelection(Pos(line, s.col), Pos(line, e.col), reveal: original.currentMatch != nil)
    }

    func detach() {
        original.onHighlight = nil
        original.onMatchesShown = nil
        original.focusProxy = nil
        let p = place, selection = original.selectionRange
        original.restore(line: p.line, column: p.column, top: p.top)
        original.setPatchSelection(selection.0, selection.1)
        removeFromSuperview()
    }
}
