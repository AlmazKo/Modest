import Foundation

extension LineDiff {
    /// Apply both diffs in coordinates of the last saved text. Insertions at a
    /// boundary precede the following replacement. Two writers at one gap must agree.
    static func merge(base: TextLines, local: TextLines, disk: TextLines) -> TextLines? {
        if local == disk || local == base { return disk }
        if disk == base { return local }
        let left = hunks(old: base, new: local), right = hunks(old: base, new: disk)
        var i = 0, j = 0, cursor = 0
        var result = [[UInt16]]()
        func append(_ h: Hunk, from lines: TextLines) {
            result.append(contentsOf: base[cursor..<h.old.lowerBound])
            result.append(contentsOf: lines[h.new])
            cursor = h.old.upperBound
        }
        while i < left.count || j < right.count {
            if i == left.count { append(right[j], from: disk); j += 1; continue }
            if j == right.count { append(left[i], from: local); i += 1; continue }
            let a = left[i], b = right[j]
            if a.old == b.old {
                guard local[a.new].elementsEqual(disk[b.new]) else { return nil }
                append(a, from: local)
                i += 1; j += 1
            } else if a.old.upperBound <= b.old.lowerBound {
                append(a, from: local)
                i += 1
            } else if b.old.upperBound <= a.old.lowerBound {
                append(b, from: disk)
                j += 1
            } else { return nil }
        }
        result.append(contentsOf: base[cursor...])
        return TextLines(result.isEmpty ? [[]] : result)
    }
}

/// A conflict in the working text can outlast the unmerged index entry, or vice versa.
enum ConflictMarkers {
    private struct Block {
        let start: Int, width: Int
        var base = false, separator = false
    }

    static func starts(in lines: TextLines) -> [Int] {
        var stack = [Block](), starts = [Int]()
        for i in lines.indices {
            let line = lines[i]
            guard line.count >= 7, let c = line.first, c == 60 || c == 124 || c == 61 || c == 62 else { continue }
            let width = line.prefix { $0 == c }.count
            guard width >= 7, width == line.count || line[width] == 32 || line[width] == 9 else { continue }
            if c == 60 {
                stack.append(Block(start: i, width: width))
                continue
            }
            guard let block = stack.last, block.width == width else { continue }
            switch c {
            case 124 where !block.base && !block.separator: stack[stack.count - 1].base = true
            case 61 where !block.separator && width == line.count: stack[stack.count - 1].separator = true
            case 62:
                stack.removeLast()
                if block.separator { starts.append(block.start) }
            default: break
            }
        }
        return starts.sorted()
    }
}

/// Snapshot the editor before leaving the main actor. Only value types cross the queue.
struct DiskCheck: Sendable {
    let url: URL
    let stamp: Stamp
    private let previous: Stamp?
    private let bufferID: ObjectIdentifier
    private let edits: Int
    private let encoding: FileEncoding
    private let local, base: TextLines?

    @MainActor init(_ doc: Doc, url: URL, stamp: Stamp) {
        self.url = url
        self.stamp = stamp
        previous = doc.onDisk
        let editor = doc.editor
        bufferID = ObjectIdentifier(editor.buffer)
        edits = editor.buffer.edits
        encoding = doc.encoding
        local = editor.isDirty ? editor.buffer.lines : nil
        base = editor.mergeBase
    }

    struct Revision: Sendable {
        let source: Stamp
        let disk: TextLines
        let encoding: FileEncoding
        let crlf, exact: Bool
        let merged: TextLines?
        let needsSave: Bool
    }

    func read() async -> Revision? {
        await Task.detached(priority: .userInitiated) { () -> Revision? in
            guard let snapshot = try? DocumentFile.snapshot(url), snapshot.stamp == stamp,
                  let decoded = TextBuffer.decode(snapshot.data, prefer: encoding) else { return nil }
            let disk = decoded.buffer.lines
            var merged: TextLines?
            if let local, decoded.exact {
                if disk == local { merged = disk }
                else if let base, stamp.canMerge {
                    merged = LineDiff.merge(base: base, local: local, disk: disk)
                    if let lines = merged, encoding != decoded.encoding {
                        let check = TextBuffer()
                        check.lines = lines
                        if check.data(as: decoded.encoding) == nil { merged = nil }
                    }
                }
            } else if local == nil { merged = disk }
            return Revision(source: snapshot.stamp, disk: disk, encoding: decoded.encoding, crlf: decoded.buffer.crlf,
                            exact: decoded.exact, merged: merged, needsSave: local != nil && merged != disk)
        }.value
    }

    @MainActor func current(in doc: Doc) -> Bool {
        let buffer = doc.editor.buffer
        return doc.url == url && doc.loading == nil && doc.onDisk == previous &&
            ObjectIdentifier(buffer) == bufferID && buffer.edits == edits &&
            doc.editor.isDirty == (local != nil) && doc.encoding == encoding && Stamp(url) == stamp
    }

    enum Outcome: Equatable { case stale, conflict, accepted }

    @MainActor func apply(_ revision: Revision, to doc: Doc, discardLocal: Bool = false) -> Outcome {
        guard current(in: doc) else { return .stale }
        guard let lines = discardLocal ? revision.disk : revision.merged else {
            doc.declined = stamp
            return .conflict
        }
        doc.htmlOptions = .init()
        doc.onDisk = revision.source
        doc.declined = nil
        doc.encoding = revision.encoding
        doc.editor.readOnly = !revision.exact
        doc.editor.reload(lines, crlf: revision.crlf, diskBase: !discardLocal && revision.needsSave ? revision.disk : nil)
        return .accepted
    }
}
