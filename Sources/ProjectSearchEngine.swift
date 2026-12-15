import Foundation
import Synchronization

// MARK: The files of a folder

/// The files the project search looks through: what git lists under the folder — tracked and new, not ignored, not
/// deleted — or, outside git, everything but hidden and built folders. Listed off the main thread and kept for 5 s.
enum ProjectFiles {
    static let queue = DispatchQueue(label: "modest.project-files", qos: .userInitiated)
    private static let walkLimit = 50_000
    private static let cache = ProjectCache<[String]>(queue: queue)

    /// Relative to the root, sorted. On the project files queue only.
    static func list(_ root: URL) -> [String] {
        cache.value(for: root, build: collect)
    }

    private static func collect(_ root: URL) -> [String] {
        var files: [String]
        if let listed = Git.files(root: root), !listed.isEmpty {
            let gone = Set(Git.deletedFiles(root: root) ?? [])
            files = gone.isEmpty ? listed : listed.filter { !gone.contains($0) }
        } else {
            files = walk(root)
        }
        files.sort()
        return files
    }

    /// Without git: everything under the root but what is hidden or built, up to a bound.
    static func walk(_ root: URL) -> [String] {
        let skipped: Set<String> = ["node_modules", "build", "target", "dist", "out", "Pods", "DerivedData", "vendor", "venv"]
        var out = [String]()
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        for case let u as URL in e {
            if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                if skipped.contains(u.lastPathComponent) { e.skipDescendants() }
            } else {
                // Enumeration can canonicalize /var to /private/var. Depth is relative to the requested root.
                out.append(u.pathComponents.suffix(e.level).joined(separator: "/"))
                if out.count >= walkLimit { break }
            }
        }
        return out
    }
}

// MARK: Go to File's matching

/// The letters typed, in order, in a file's name, as IDEA's Go to File takes them: in pieces that each begin a word of
/// the name ("pse" finds ProjectSearch.swift, "tree" FileTree.swift, "ree" nothing). Before a "/" they are folders on the way
/// ("src/main" finds src/main.swift and Sources/main.swift). ":12" at the end is a line to go to, not part of the name.
struct FileQuery {
    private enum Score {
        static let folderLetter = 5
        static let nameLetter = 10
        static let wordStart = 20
        static let firstLetter = 15
        static let maxOffsetPenalty = 10
        static let adjacent = 12
        static let gapPenalty = 4
        static let prefix = 60
        static let exactStem = 80
        static let nameUnitsPerPenalty = 3
        static let pathUnitsPerPenalty = 12
    }

    let name: [UInt16]       // lower-cased
    let folders: [UInt16]?   // lower-cased, "/" kept; nil without a "/"
    let line: Int?, column: Int?

    init(_ text: String) {
        var t = text.trimmingCharacters(in: .whitespaces)
        var numbers = [Int]()
        while numbers.count < 2, let colon = t.lastIndex(of: ":"), let n = Int(t[t.index(after: colon)...]) {
            numbers.insert(n, at: 0)
            t = String(t[..<colon])
        }
        line = numbers.first
        column = numbers.count > 1 ? numbers[1] : nil
        let lower = Array(t.lowercased().utf16)
        if let slash = lower.lastIndex(of: 47) {
            folders = Array(lower[..<slash])
            name = Array(lower[(slash + 1)...])
        } else {
            folders = nil
            name = lower
        }
    }

    var isEmpty: Bool { name.isEmpty && (folders?.isEmpty ?? true) }

    /// The score of `path` (relative), and where in it the typed letters were found; nil: they are not all there.
    func match(_ path: String) -> (score: Int, hits: [Int])? {
        let units = Array(path.utf16)
        let start = (units.lastIndex(of: 47) ?? -1) + 1
        var hits = [Int]()
        var score = 0
        if let folders, !folders.isEmpty {
            // The folders: their letters in order in the path before the name, a bonus for each part found at a folder's start.
            guard let f = FileQuery.subsequence(folders, in: units, 0..<start) else { return nil }
            hits = f
            score += Score.folderLetter * folders.count
        }
        if !name.isEmpty {
            guard let (s, h) = FileQuery.best(name, in: units, start) else { return nil }
            hits += h
            score += s
        }
        score -= (units.count - start) / Score.nameUnitsPerPenalty + units.count / Score.pathUnitsPerPenalty   // a shorter name, a shallower file
        return (score, hits)
    }

    private static func lower(_ u: UInt16) -> UInt16 { u >= 65 && u <= 90 ? u + 32 : (u >= 0x410 && u <= 0x42F ? u + 32 : u) }

    private static func subsequence(_ q: [UInt16], in s: [UInt16], _ range: Range<Int>) -> [Int]? {
        var out = [Int](), i = range.lowerBound
        for c in q {
            while i < range.upperBound && lower(s[i]) != c { i += 1 }
            guard i < range.upperBound else { return nil }
            out.append(i)
            i += 1
        }
        return out
    }

    /// A word of a name starts at its first letter, after ". _ - space", and at a capital after a small letter.
    private static func isWordStart(_ s: [UInt16], _ i: Int, _ start: Int) -> Bool {
        if i == start { return true }
        let p = s[i - 1], c = s[i]
        if p == 46 || p == 95 || p == 45 || p == 32 { return true }
        return c >= 65 && c <= 90 && p >= 97 && p <= 122
    }

    /// The best way to find `q` in the name s[start...]: each letter where it scores most — a word's start, or right
    /// after the letter before — worked out over every place a letter can be (the names are short).
    private static func best(_ q: [UInt16], in s: [UInt16], _ start: Int) -> (Int, [Int])? {
        let n = s.count - start, m = q.count
        guard m <= n, subsequence(q, in: s, start..<s.count) != nil else { return nil }
        let none = Int.min / 2
        var score = [[Int]](repeating: [Int](repeating: none, count: n), count: m)
        var from = [[Int]](repeating: [Int](repeating: -1, count: n), count: m)
        for k in 0..<m {
            var bestBefore = none, bestAt = -1   // the best score of the letter before, at a place before j - 1
            for j in 0..<n {
                if k > 0 && j >= 2 && score[k - 1][j - 2] > bestBefore { bestBefore = score[k - 1][j - 2]; bestAt = j - 2 }
                guard lower(s[start + j]) == q[k] else { continue }
                // As IDEA has it, a letter is either right after the one before or at the start of a word: "OrderServ"
                // is Order·Service, never the o, r, d, e, r strewn through AdminProTraderTasks.
                let wordStart = isWordStart(s, start + j, start)
                var here = Score.nameLetter + (wordStart ? Score.wordStart : 0) + (j == 0 ? Score.firstLetter : 0)
                if k == 0 {
                    guard wordStart else { continue }
                    here -= min(j, Score.maxOffsetPenalty)   // the later the first letter, the worse
                    score[k][j] = here
                    continue
                }
                let joined = j >= 1 && score[k - 1][j - 1] > none ? score[k - 1][j - 1] + Score.adjacent : none
                let apart = wordStart && bestBefore > none ? bestBefore - Score.gapPenalty : none
                if joined == none && apart == none { continue }
                if joined >= apart { score[k][j] = joined + here; from[k][j] = j - 1 } else { score[k][j] = apart + here; from[k][j] = bestAt }
            }
        }
        guard let end = (0..<n).max(by: { score[m - 1][$0] < score[m - 1][$1] }), score[m - 1][end] > none else { return nil }
        var hits = [Int](repeating: 0, count: m), j = end
        for k in stride(from: m - 1, through: 0, by: -1) {
            hits[k] = start + j
            j = from[k][j]
        }
        var total = score[m - 1][end]
        let whole = Array(s[start...]).map(lower)
        if whole.starts(with: q) { total += Score.prefix }   // the name begins with what was typed
        if let dot = whole.firstIndex(of: 46), Array(whole[..<dot]) == q { total += Score.exactStem }   // it is the name, the extension aside
        return (total, hits)
    }
}

// MARK: Find in Files' search

/// A line that holds what was searched for: one row of Find in Files, however many times it is there.
struct TextHit {
    let file: Int              // into the search's file list
    let line: Int              // 0-based
    let text: String           // the line from its first non-blank, cut at 300 characters
    let ranges: [NSRange]      // the matches in `text`
    let start: Int, end: Int   // the first match, in the line's own columns
}

/// One run of Find in Files, cancelled when the query changes. Files are read one after another off the main thread;
/// a file that cannot hold the text (the bytes say so before decoding) is passed over.
final class TextSearch: Sendable {
    static let limit = 1000          // rows: past it IDEA too says "1000+"
    private static let batchRows = 200
    private static let deliveryInterval: TimeInterval = 0.05
    private static let previewUnits = 300
    static let biggest = 20 << 20    // bytes: bigger files are not searched

    private let stopped = Mutex(false)
    var cancelled: Bool {
        get { stopped.withLock { $0 } }
        set { stopped.withLock { $0 = newValue } }
    }

    /// The files `mask` lets through: "*.kt, *.java", "!*.min.js"; empty lets all through.
    static func masked(_ files: [String], _ mask: String) -> [String] {
        let parts = mask.split(whereSeparator: { $0 == "," || $0 == ";" }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !parts.isEmpty else { return files }
        let wanted = parts.filter { !$0.hasPrefix("!") }, unwanted = parts.filter { $0.hasPrefix("!") }.map { String($0.dropFirst()) }
        func fits(_ pattern: String, _ path: String) -> Bool {
            let name = pattern.contains("/") ? path : String(path[(path.lastIndex(of: "/").map { path.index(after: $0) } ?? path.startIndex)...])
            return fnmatch(pattern, name, 0) == 0
        }
        return files.filter { f in (wanted.isEmpty || wanted.contains { fits($0, f) }) && !unwanted.contains { fits($0, f) } }
    }

    /// Searches `files` under `root`; `deliver` gets rows as they come (on the main thread), then `done` with how many
    /// files had them. Not called once cancelled.
    func run(root: URL, files: [String], query: SearchQuery, deliver: @escaping @MainActor ([TextHit]) -> Void, done: @escaping @MainActor (_ files: Int, _ more: Bool) -> Void) {
        let searcher = Searcher(query)
        guard searcher.isValid, !query.text.isEmpty else { DispatchQueue.main.async { if !self.cancelled { done(0, false) } }; return }
        // Plain ASCII text can be looked for in the bytes first: most files do not hold it, and are never decoded.
        let ascii = !query.regex && query.text.utf8.allSatisfy { $0 < 128 } ? Array(query.text.utf8) : nil
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            var batch = [TextHit](), sent = 0, withHits = 0, last = ProcessInfo.processInfo.systemUptime
            func flush() {
                guard !batch.isEmpty else { return }
                let rows = batch
                batch.removeAll()
                DispatchQueue.main.async { if !self.cancelled { deliver(rows) } }
            }
            for (i, path) in files.enumerated() {
                if cancelled { return }
                if sent + batch.count >= TextSearch.limit { break }
                let url = root.appendingPathComponent(path)
                guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), !data.isEmpty, data.count <= TextSearch.biggest else { continue }
                let wide = FileEncoding.bom(of: data).map { $0.encoding != .utf8 } ?? false || FileEncoding.wideWithoutBOM(data) != nil
                if let ascii, !wide, !TextSearch.holds(data, ascii, matchCase: query.matchCase) { continue }
                guard let text = TextBuffer.decode(data) else { continue }   // not text
                let lines = text.buffer.lines
                let end = max(0, lines.count - 1)
                let found = searcher.search(lines, from: Pos(0, 0), to: Pos(end, lines[end].count))
                guard !found.isEmpty else { continue }
                withHits += 1
                var at = 0
                while at < found.count, sent + batch.count < TextSearch.limit {
                    let line = found[at].line
                    var ranges = [Match]()
                    while at < found.count && found[at].line == line { ranges.append(found[at]); at += 1 }
                    batch.append(TextSearch.row(file: i, line: line, lines[line], ranges))
                }
                if ProcessInfo.processInfo.systemUptime - last > Self.deliveryInterval || batch.count >= Self.batchRows { sent += batch.count; flush(); last = ProcessInfo.processInfo.systemUptime }
            }
            let more = sent + batch.count >= TextSearch.limit
            flush()
            DispatchQueue.main.async { if !self.cancelled { done(withHits, more) } }
        }
    }

    private static func row(file: Int, line: Int, _ l: [UInt16], _ found: [Match]) -> TextHit {
        var lead = 0
        while lead < l.count && (l[lead] == 32 || l[lead] == 9) { lead += 1 }
        let cut = min(l.count, lead + previewUnits)
        let ranges = found.compactMap { m -> NSRange? in
            let s = max(m.start, lead), e = min(m.end, cut)
            return e > s ? NSRange(location: s - lead, length: e - s) : nil
        }
        return TextHit(file: file, line: line, text: String(decoding: l[lead..<cut], as: UTF16.self), ranges: ranges, start: found[0].start, end: found[0].end)
    }

    /// Whether the bytes hold the ASCII text anywhere, letters of either case when `matchCase` is off.
    static func holds(_ data: Data, _ needle: [UInt8], matchCase: Bool) -> Bool {
        guard !needle.isEmpty else { return true }
        if matchCase { return data.range(of: Data(needle)) != nil }
        let low = needle.map { $0 >= 65 && $0 <= 90 ? $0 + 32 : $0 }
        return data.withUnsafeBytes { (p: UnsafeRawBufferPointer) -> Bool in
            let n = p.count, m = low.count
            guard n >= m else { return false }
            let first = low[0], firstUp = first >= 97 && first <= 122 ? first - 32 : first
            var i = 0
            while i <= n - m {
                let c = p[i]
                if c == first || c == firstUp {
                    var k = 1
                    while k < m {
                        var b = p[i + k]
                        if b >= 65 && b <= 90 { b += 32 }
                        if b != low[k] { break }
                        k += 1
                    }
                    if k == m { return true }
                }
                i += 1
            }
            return false
        }
    }
}
