import Foundation

extension Git {
    struct Commit: Sendable {
        let id: String, parent: String?, date: String, time: String, timestamp: Date, author: String, subject: String
        let position: Int?   // in the unfiltered log at the tip captured by the picker
        var short: String { String(id.prefix(8)) }

        // A merge shows what it brought into its first parent. A root compares with the empty tree.
        func comparison(from base: String?) -> [String] {
            ["diff-tree", "--root", "-r", "--no-commit-id", "--no-ext-diff", "--no-textconv", "--no-color", "-M"]
                + (base.map { [$0, id] } ?? [id])
        }
    }

    struct Version: Equatable, Sendable {
        let mode, id: String
        var absent: Bool { mode == "000000" }
    }

    struct Change: Sendable {
        let before, after: Version
        let commit: Commit, path: String, previous: String?, kind: String
        let added: Int?, deleted: Int?
        var binary: Bool { added == nil || deleted == nil }
    }

    /// One tree leaf and one tab. Parts run from the oldest selected change to the newest.
    struct ReviewFile: Sendable {
        let parts: [Change]
        let connected: Bool
        let path: String, previous: String?, kind: String
        var first: Change { parts[0] }
        var last: Change { parts[parts.count - 1] }
        var commit: Commit { last.commit }
        var size: Int64?
        var reference: String { parts.count == 1 ? commit.short : first.commit.short + "…" + commit.short }

        init?(_ changes: [Change]) {
            guard let start = changes.first, let end = changes.last else { return nil }
            parts = changes
            let origin = start.previous ?? start.path
            // A merge and a commit on its side branch can introduce the same blob twice.
            connected = zip(changes, changes.dropFirst()).allSatisfy { $0.after == $1.before || $0.after == $1.after }
            if connected, start.before == end.after, origin == end.path || start.before.absent { return nil }
            path = end.after.absent ? origin : end.path
            previous = start.before.absent || origin == path ? nil : origin
            if changes.count == 1 { kind = start.kind }
            else if start.before.absent { kind = "A" }
            else if end.after.absent { kind = "D" }
            else { kind = previous == nil ? "M" : "R" }
        }

        func includes(_ commit: Commit) -> Bool { parts.contains { $0.commit.id == commit.id } }
    }

    static func grouped(_ changes: [Change], root: URL) -> [ReviewFile] {
        var groups = [String: [Change]]()
        for change in changes.reversed() {
            if let old = change.previous, change.kind == "R", groups[change.path] == nil,
               let prior = groups.removeValue(forKey: old) {
                groups[change.path] = prior
            }
            groups[change.path, default: []].append(change)
        }
        var result = groups.values.compactMap(ReviewFile.init)
        // A deleted file's size belongs to the parent. Never stat a path in the working tree.
        let batches = Dictionary(grouping: result.indices) { i in
            result[i].kind == "D" ? result[i].first.commit.parent : result[i].commit.id
        }
        for (revision, indices) in batches {
            guard let revision else { continue }
            for start in stride(from: 0, to: indices.count, by: 256) {
                let batch = indices[start...].prefix(256)
                let args = ["--literal-pathspecs", "ls-tree", "-l", "-z", revision, "--"] + batch.map { result[$0].path }
                guard let data = run(args, in: root) else { continue }
                var sizes = [String: Int64]()
                for entry in data.split(separator: 0) {
                    let parts = entry.split(separator: 9, maxSplits: 1)
                    guard parts.count == 2, let bytes = parts[0].split(separator: 32).last else { continue }
                    sizes[String(decoding: parts[1], as: UTF8.self)] = Int64(String(decoding: bytes, as: UTF8.self))
                }
                for i in batch { result[i].size = sizes[result[i].path] }
            }
        }
        return result
    }

    static let historyPage = 100

    /// Pin pagination and searches to the commit that was current when the picker opened.
    static func tip(_ root: URL, request: Request) -> String? {
        run(["rev-parse", "--verify", "HEAD"], in: root, request: request).map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .newlines) }
    }

    static func history(_ root: URL, tip: String, query: String, skip: Int, limit: Int = historyPage + 1, request: Request? = nil) -> [Commit]? {
        var args = ["log", "-z", "--format=%H%x00%P%x00%ci%x00%ct%x00%an%x00%s", "--no-color", "--no-show-signature",
                    "--encoding=UTF-8", "--skip=\(skip)", "-n", String(limit)]
        var revision = tip
        if !query.isEmpty {
            // Only a verified object ID can replace the revision. Other input is a literal message search.
            if (4...64).contains(query.count), query.allSatisfy(\.isHexDigit),
               let id = run(["rev-parse", "--verify", query.lowercased() + "^{commit}"], in: root, request: request)
                .map({ String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .newlines) }),
               id.hasPrefix(query.lowercased()), run(["merge-base", "--is-ancestor", id, tip], in: root, request: request) != nil {
                revision = id
                args.append("--no-walk")
            } else {
                args += ["--fixed-strings", "--regexp-ignore-case", "--grep=" + query]
            }
        }
        guard let log = run(args + [revision, "--"], in: root, request: request) else { return nil }
        var records = log.split(separator: 0, omittingEmptySubsequences: false)[...]
        var commits = [Commit]()
        while records.count >= 6 {
            let fields = records.prefix(6).map { String(decoding: $0, as: UTF8.self) }
            commits.append(Commit(id: fields[0], parent: fields[1].split(separator: " ").first.map(String.init),
                                  date: String(fields[2].prefix(10)), time: String(fields[2].dropFirst(11).prefix(5)),
                                  timestamp: Date(timeIntervalSince1970: Double(fields[3]) ?? 0), author: fields[4], subject: fields[5],
                                  position: query.isEmpty ? skip + commits.count : nil))
            records = records.dropFirst(6)
        }
        return commits
    }

    /// The log order also accounts for merges. The first parent alone may skip rows in the picker.
    static func neighbors(of commit: Commit, tip: String, root: URL) -> (older: Commit?, newer: Commit?) {
        guard let index = commit.position ?? position(of: commit.id, tip: tip, root: root),
              let page = history(root, tip: tip, query: "", skip: max(0, index - 1), limit: 3),
              let row = page.firstIndex(where: { $0.id == commit.id }) else { return (nil, nil) }
        return (row + 1 < page.count ? page[row + 1] : nil, row > 0 ? page[row - 1] : nil)
    }

    /// Search results have no absolute row. Read only IDs until we reach the selected commit.
    private static func position(of id: String, tip: String, root: URL) -> Int? {
        if id == tip { return 0 }
        let target = Data(id.utf8)
        var skip = 0, count = 512
        while let data = run(["rev-list", "--skip=\(skip)", "-n", String(count), tip, "--"], in: root) {
            if let match = data.range(of: target) { return skip + match.lowerBound / (target.count + 1) }
            if data.count < count * (target.count + 1) { break }
            skip += count
            count = min(count * 2, 65536)
        }
        return nil
    }

    struct CommitDetails: Sendable {
        let message, author, authored, committer, committed: String
        let parents: [String]
        var tags = [String](), branches = [String]()

        func tooltip(_ id: String) -> String {
            let metadata = [author, committed, id].joined(separator: "\n")
            let ancestry = parents.map { String(localized: .gitParent) + "  " + $0 }.joined(separator: "\n")
            return [message, metadata, ancestry].filter { !$0.isEmpty }.joined(separator: "\n\n")
        }
    }

    /// Keep full messages and refs out of the paged history list.
    static func reviewDetails(_ commits: [Commit], root: URL) -> [String: CommitDetails] {
        let format = "--format=%H%x00%B%x00%an <%ae>%x00%ai%x00%cn <%ce>%x00%ci%x00%P"
        let args = ["log", "--no-walk", "-z", "--no-color", "--no-show-signature", "--encoding=UTF-8", format]
        guard let data = run(args + commits.map(\.id) + ["--"], in: root) else { return [:] }
        var records = data.split(separator: 0, omittingEmptySubsequences: false)[...]
        var details = [String: CommitDetails]()
        while records.count >= 7 {
            let fields = records.prefix(7).map { String(decoding: $0, as: UTF8.self) }
            details[fields[0]] = CommitDetails(message: fields[1].trimmingCharacters(in: .newlines),
                                               author: fields[2], authored: fields[3], committer: fields[4],
                                               committed: fields[5], parents: fields[6].split(separator: " ").map(String.init))
            records = records.dropFirst(7)
        }
        // Annotated tags point to a tag object. The peeled line carries the commit ID.
        guard let refs = run(["show-ref", "--dereference"], in: root) else { return details }
        for line in refs.split(separator: 10) {
            let pair = line.split(separator: 32, maxSplits: 1)
            guard pair.count == 2 else { continue }
            let id = String(decoding: pair[0], as: UTF8.self)
            guard details[id] != nil else { continue }
            let ref = String(decoding: pair[1], as: UTF8.self)
            if ref.hasPrefix("refs/tags/") {
                let name = ref.dropFirst("refs/tags/".count)
                details[id]?.tags.append(String(name.hasSuffix("^{}") ? name.dropLast(3) : name))
            } else if ref.hasPrefix("refs/heads/") {
                details[id]?.branches.append(String(ref.dropFirst("refs/heads/".count)))
            } else if ref.hasPrefix("refs/remotes/"), !ref.hasSuffix("/HEAD") {
                details[id]?.branches.append(String(ref.dropFirst("refs/remotes/".count)))
            }
        }
        return details
    }

    /// Raw and numstat describe the same paths in the same order. Only the raw list has the change type.
    static func changes(_ commit: Commit, root: URL) -> [Change]? {
        guard let data = run(commit.comparison(from: commit.parent) + ["--raw", "--no-abbrev", "--numstat", "-z", "--"], in: root) else { return nil }
        var fields = data.split(separator: 0)[...]
        func next() -> String? { fields.popFirst().map { String(decoding: $0, as: UTF8.self) } }
        var paths = [(String, String?, String, Version, Version)]()
        while fields.first?.first == 58 {
            guard let header = next()?.dropFirst().split(separator: " "), header.count == 5,
                  let letter = header[4].first, let first = next() else { return nil }
            let renamed = letter == "R" || letter == "C"
            guard let path = renamed ? next() : first else { return nil }
            let before = Version(mode: String(header[0]), id: String(header[2]))
            let after = Version(mode: String(header[1]), id: String(header[3]))
            paths.append((path, renamed ? first : nil, String(letter), before, after))
        }
        var result = [Change]()
        for (path, old, kind, before, after) in paths {
            guard let stat = next() else { return nil }
            let counts = stat.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard counts.count == 3 else { return nil }
            if counts[2].isEmpty { fields = fields.dropFirst(2) }   // old and new names in a rename
            result.append(Change(before: before, after: after, commit: commit, path: path,
                                 previous: old, kind: kind, added: Int(counts[0]), deleted: Int(counts[1])))
        }
        return result
    }

    private static let patchLimit = 8 * 1024 * 1024

    static func patch(_ file: ReviewFile, root: URL) -> CommitDiff {
        if file.first.binary || file.last.binary { return CommitDiff(note: String(localized: .gitBinaryFile)) }
        let data: Data?
        var replayed: (before: Data, after: Data)?
        if file.connected {
            data = patchData(file, root: root)
        } else if let combined = replay(file, root: root) {
            data = combined.patch
            replayed = (combined.before, combined.after)
        } else {
            // A skipped edit can be a prerequisite. Do not invent a resolution or show it as selected.
            var result = sections(file, root: root)
            result.prepareSyntax(path: file.path, previous: file.previous) { _ in nil }
            return result
        }
        guard let data else { return CommitDiff(note: String(localized: .gitChangesFailed)) }
        guard data.count <= patchLimit else { return CommitDiff(note: String(localized: .gitLargeDiff)) }
        if data.isEmpty { return CommitDiff(note: String(localized: .gitNoChanges)) }
        guard let decoded = TextBuffer.decode(data) else { return CommitDiff(note: String(localized: .gitBinaryFile)) }
        var result = CommitDiff(lines: decoded.buffer.lines)
        result.prepareSyntax(path: file.path, previous: file.previous) { old in
            if let replayed { return old ? replayed.before : replayed.after }
            let version = old ? file.first.before : file.last.after
            guard !version.absent, version.mode != "160000" else { return nil }
            return run(["cat-file", "blob", version.id], in: root, limit: DocumentFile.stagedSize)
        }
        return result
    }

    private static func patchData(_ file: ReviewFile, root: URL) -> Data? {
        // Restrict a rename followed by edits to its two blobs. The old name can already
        // belong to a different file and a large rewrite can defeat Git's rename detection.
        let old = file.first.before, new = file.last.after
        if file.parts.count > 1, file.previous != nil, old.id != new.id, old.mode == new.mode,
           old.mode != "160000" {
            return run(["diff", "--no-ext-diff", "--no-textconv", "--no-color", "--unified=3", old.id, new.id, "--"],
                       in: root, limit: patchLimit)
        }
        var base = file.first.commit.parent
        if base == nil, file.parts.count > 1 {
            // --root only works for a single root commit. Compute the empty tree ID without writing it.
            guard let id = run(["hash-object", "-t", "tree", "--stdin"], in: root) else { return nil }
            base = String(decoding: id, as: UTF8.self).trimmingCharacters(in: .newlines)
        }
        let paths = [file.previous, file.path].compactMap { $0 }
        let args = ["--literal-pathspecs"] + file.commit.comparison(from: base) + ["-p", "--unified=3", "--"] + paths
        return run(args, in: root, limit: patchLimit)
    }

    /// Only needed when an unselected commit also touched this path. Replay each selected delta
    /// onto the running result in a private directory, never in the checkout, index or object store.
    private static func replay(_ file: ReviewFile, root: URL) -> (patch: Data, before: Data, after: Data)? {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        func blob(_ version: Version) -> Data? {
            if version.absent { return Data() }
            guard let bytes = run(["cat-file", "blob", version.id], in: root, limit: patchLimit),
                  bytes.count <= patchLimit else { return nil }
            return bytes
        }
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? manager.removeItem(at: folder) }
            guard let original = blob(file.first.before), var current = blob(file.first.after) else { return nil }
            let ours = folder.appendingPathComponent("ours"), base = folder.appendingPathComponent("base")
            let theirs = folder.appendingPathComponent("theirs")
            for part in file.parts.dropFirst() {
                guard let before = blob(part.before), let after = blob(part.after) else { return nil }
                if current == after { continue }
                if current == before { current = after; continue }
                try current.write(to: ours)
                try before.write(to: base)
                try after.write(to: theirs)
                guard let merged = run(["merge-file", "-p", "ours", "base", "theirs"], in: folder, limit: patchLimit),
                      merged.count <= patchLimit else { return nil }
                current = merged
            }
            try original.write(to: base)
            try current.write(to: ours)
            let args = ["diff", "--no-index", "--no-color", "--no-ext-diff", "--no-textconv", "--", "base", "ours"]
            guard let patch = run(args, in: folder, limit: patchLimit, allowDifferences: true) else { return nil }
            return (patch, original, current)
        } catch { return nil }
    }

    private static func sections(_ file: ReviewFile, root: URL) -> CommitDiff {
        var parts = [(String, CommitDiff)](), remaining = patchLimit
        for change in file.parts {
            guard let single = ReviewFile([change]), let data = patchData(single, root: root) else {
                return CommitDiff(note: String(localized: .gitChangesFailed))
            }
            remaining -= data.count
            if remaining < 0 { return CommitDiff(note: String(localized: .gitLargeDiff)) }
            guard let decoded = TextBuffer.decode(data) else { return CommitDiff(note: String(localized: .gitBinaryFile)) }
            let title = change.commit.short + "  " + change.commit.subject
            parts.append((title, CommitDiff(lines: decoded.buffer.lines)))
        }
        return CommitDiff(sections: parts)
    }
}

/// A unified patch. Row positions belong to the two revisions, not to the document behind the review.
struct CommitDiff: Sendable {
    struct Row: Sendable {
        let old, new: Int
        let kind: UInt16
        var breakBefore = false
        var tint: UInt32 {
            switch kind {
            case 43: return rgb(0x24B35B, 35)
            case 45: return rgb(0xEF4651, 33)
            case 64: return rgb(0x488CE5, 28)
            default: return 0
            }
        }
    }

    let lines: TextLines
    let rows: [Row]
    let digits: Int

    struct Source: Sendable {
        let lines: TextLines
        let language: Language
        let localRows: [Int32]?
    }
    private(set) var before: Source?, after: Source?

    /// Source lines have the same columns in the review and the two parsers.
    mutating func prepareSyntax(path: String, previous: String?, contents: (Bool) -> Data?) {
        func source(old: Bool) -> Source? {
            guard rows.contains(where: { old ? $0.kind == 45 : $0.new > 0 }) else { return nil }
            let url = URL(fileURLWithPath: old ? previous ?? path : path, isDirectory: false)
            let text: TextLines
            var localRows: [Int32]?
            if let data = contents(old), data.count <= DocumentFile.stagedSize, let decoded = TextBuffer.decode(data) {
                text = decoded.buffer.lines
            } else {
                // Very large files and separate patches have no single, cheap source snapshot.
                var excerpts = [[UInt16]](), indices = [Int32](repeating: -1, count: rows.count)
                for (i, row) in rows.enumerated() {
                    if row.breakBefore || row.kind == 64 { excerpts.append([]) }
                    guard (old ? row.old : row.new) > 0 else { continue }
                    indices[i] = Int32(excerpts.count)
                    excerpts.append(lines[i])
                }
                text = TextLines(excerpts)
                localRows = indices
            }
            let language = Language(url: url, lines: text)
            return language == .plain ? nil : Source(lines: text, language: language, localRows: localRows)
        }
        before = source(old: true)
        after = source(old: false)
    }

    init(note: String) {
        lines = [Array(note.utf16)]
        rows = []
        digits = 3
    }

    init(sections: [(String, CommitDiff)]) {
        var text = [Array(String(localized: .gitSeparatePatches).utf16)]
        var result = [Row(old: 0, new: 0, kind: 0)]
        for (title, patch) in sections {
            text.append(Array(title.utf16))
            result.append(Row(old: 0, new: 0, kind: 64))
            text.append(contentsOf: patch.lines)
            result.append(contentsOf: patch.rows)
        }
        lines = TextLines(text)
        rows = result
        digits = sections.map { $0.1.digits }.max() ?? 3
    }

    init(lines source: TextLines) {
        var old = 0, new = 0, widest = 0, result = [Row](), text = [[UInt16]]()
        var inHunk = false, breakBefore = false
        for line in source {
            if line.starts(with: [64, 64, 32]) {
                let header = String(decoding: line.prefix(96), as: UTF16.self).split(separator: " ")
                guard header.count >= 3,
                      let a = Int(header[1].dropFirst().prefix(while: \.isNumber)),
                      let b = Int(header[2].dropFirst().prefix(while: \.isNumber)) else { continue }
                old = a
                new = b
                inHunk = true
                breakBefore = !result.isEmpty
                continue
            }
            guard inHunk, let kind = line.first else { continue }
            var a = 0, b = 0
            switch kind {
            case 43: b = new; new += 1
            case 45: a = old; old += 1
            case 32: a = old; b = new; old += 1; new += 1
            case 92: continue   // Git's missing-newline annotation
            default: inHunk = false; continue
            }
            widest = max(widest, a, b)
            result.append(Row(old: a, new: b, kind: kind, breakBefore: breakBefore))
            text.append(Array(line.dropFirst()))
            breakBefore = false
        }
        if text.isEmpty {
            text.append(Array(String(localized: .gitNoText).utf16))
            result.append(Row(old: 0, new: 0, kind: 0))
        }
        digits = max(3, String(widest).count)
        rows = result
        lines = TextLines(text)
    }
}


extension CommitDiff {
    @MainActor final class Colors {
        private let source: Source
        private let highlighter = Highlighter()

        init(_ source: Source, redraw: @escaping () -> Void) {
            self.source = source
            highlighter.onChange = redraw
            let preparation: SyntaxTree.Preparation?
            if case .code(let code) = source.language, code != .json || !Highlighter.largeJSON(source.lines) {
                preparation = SyntaxTree.Preparation(code, source.lines)
            } else { preparation = nil }
            highlighter.setLanguage(source.language, lines: source.lines, prepared: preparation)
        }

        func color(_ row: Int, number: Int, length: Int, into kinds: inout [UInt8]) -> Bool {
            let line = source.localRows.map { Int($0[row]) } ?? number - 1
            guard source.lines.indices.contains(line), source.lines.length(line) == length else { return false }
            highlighter.tokenize(line, source.lines, &kinds)
            return true
        }
    }
}
