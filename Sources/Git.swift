import Foundation
import Synchronization

/// Git through its command-line tool, off the main thread: what a file is in
/// HEAD, which files of the work tree changed, the branch. Without git installed everything is nil.
enum Git {
    static let queue = DispatchQueue(label: "modest.git", qos: .utility)

    /// The real binary: /usr/bin/git is a shim that offers to install the developer tools when they are missing.
    private static let tool: String? = ["/Library/Developer/CommandLineTools/usr/bin/git",
                                        "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
                                        "/opt/homebrew/bin/git", "/usr/local/bin/git"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }
        .map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }

    // Repository config can invoke external tools even for status. Keep all Git
    // queries in one read-only sandbox and fail closed if it cannot be started.
    static let profile = """
    (version 1)
    (allow default)
    (deny process-fork process-exec network* file-write*)
    (allow process-exec (literal (param "GIT")))
    (allow file-write-data (literal "/dev/null"))
    """

    /// What changed in a work tree, by absolute path.
    struct Status {
        var files = [String: Character]()     // M modified, A added, ? untracked, R renamed, D deleted, U unmerged
        var originals = [String: String]()    // repository-relative destination -> source for a rename
        var changedFolders = [String: Character]()   // every folder with a change somewhere below it: A all of it new, M else
        var untrackedFolders = [String]()     // new folders, reported whole: all in them is new
        var ignored = Set<String>()           // what .gitignore and the like leave out: files, and folders whole

        /// Left out of the repository by an ignore rule — itself, or a folder it is in.
        func isIgnored(_ path: String) -> Bool {
            if ignored.isEmpty { return false }
            var p = path
            while p.count > 1 {
                if ignored.contains(p) { return true }
                p = (p as NSString).deletingLastPathComponent
            }
            return false
        }

        /// The file's mark, if it has one.
        func mark(of path: String) -> Character? {
            if let m = files[path] { return m }
            return untrackedFolders.contains(where: { path.hasPrefix($0 + "/") }) ? "?" : nil
        }

        /// What the tree lists when it shows changes only: a changed file, or a folder with a change below it.
        /// A folder that only lost files has nothing to show, and is not one.
        func touches(_ path: String) -> Bool {
            if isIgnored(path) { return false }
            if mark(of: path) != nil { return true }
            guard folderMark(of: path) != nil else { return false }
            let below = path + "/"
            return files.contains { $0.value != "D" && $0.key.hasPrefix(below) }
                || untrackedFolders.contains { $0 == path || $0.hasPrefix(below) || path.hasPrefix($0 + "/") }
        }

        /// Stop when an ancestor already has the same mark, or contains a modification.
        mutating func markFolders(above path: String, as kind: Character, root: String) {
            var folder = (path as NSString).deletingLastPathComponent
            while folder.count >= root.count {
                let was = changedFolders[folder]
                if was == "M" || was == kind { break }
                changedFolders[folder] = kind
                if folder == root || folder == "/" { break }
                folder = (folder as NSString).deletingLastPathComponent
            }
        }

        func hasChanges(folder path: String) -> Bool { folderMark(of: path) != nil }

        /// What changed below a folder, as its name is coloured (IDEA's directories with changed descendants): A when
        /// all of it is new — a new folder, or new files only — M when anything was modified, renamed or deleted.
        func folderMark(of path: String) -> Character? {
            if let m = changedFolders[path] { return m }
            return untrackedFolders.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) ? "A" : nil
        }
    }

    /// The work tree `url` is in: the nearest folder upwards that has a .git.
    static func root(of url: URL) -> URL? {
        var dir = url.resolvingSymlinksInPath()
        while dir.path != "/" {
            if FileManager.default.fileExists(atPath: dir.appendingPathComponent(".git").path) { return dir }
            dir.deleteLastPathComponent()
        }
        return nil
    }

    /// One history query can run several commands. Cancellation also covers the interval
    /// between checking the request and launching its next process.
    final class Request: Sendable {
        private let state = Mutex<(cancelled: Bool, process: Process?)>((false, nil))

        var isCancelled: Bool { state.withLock { $0.cancelled } }

        func start(_ process: Process) throws {
            if isCancelled { throw CancellationError() }
            try process.run()
            let cancelled = state.withLock {
                $0.process = process
                return $0.cancelled
            }
            if cancelled && process.isRunning { process.terminate() }
        }

        func cancel() {
            let process = state.withLock {
                $0.cancelled = true
                return $0.process
            }
            if let process, process.isRunning { process.terminate() }
        }

        func finish() { state.withLock { $0.process = nil } }
    }

    static func run(_ args: [String], in root: URL, limit: Int? = nil, allowDifferences: Bool = false, revisions: [String] = [], request: Request? = nil) -> Data? {
        guard let tool else { return nil }
        Trace.mark("git " + args.prefix(2).joined(separator: " "))
        let process = Process(), out = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-D", "GIT=" + tool, "-p", profile, tool, "-C", root.path,
                             "--no-optional-locks", "--no-pager", "-c", "core.fsmonitor=false",
                             "-c", "core.hooksPath=/dev/null", "-c", "protocol.allow=never"] + args
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "GIT_TERMINAL_PROMPT": "0",
                               "GIT_NO_LAZY_FETCH": "1", "GIT_CONFIG_NOSYSTEM": "1", "LC_ALL": "C"]
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        // Long ref lists can exceed ARG_MAX. Only resolved object IDs go to Git's --stdin.
        let input = revisions.isEmpty ? nil : Pipe()
        if let input { process.standardInput = input }
        else { process.standardInput = FileHandle.nullDevice }
        // waitUntilExit polls the run loop after EOF, adding a delay to short Git commands.
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            if let request { try request.start(process) }
            else { try process.run() }
        } catch { return nil }
        defer { request?.finish() }
        if let writer = input?.fileHandleForWriting {
            // Cancellation can close the reader while a large set of tips is still in flight.
            _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
            DispatchQueue.global(qos: .userInitiated).async {
                defer { try? writer.close() }
                try? writer.write(contentsOf: Data((revisions.joined(separator: "\n") + "\n").utf8))
            }
        }
        let stream = out.fileHandleForReading
        var data = Data()
        let maximum = limit ?? (64 << 20)
        do {
            while let chunk = try stream.read(upToCount: 65536), !chunk.isEmpty {
                data.append(chunk)
                if data.count > maximum {
                    try? stream.close()
                    if process.isRunning { process.terminate() }
                    exited.wait()
                    return limit == nil ? nil : data
                }
            }
        } catch {
            try? stream.close()
            exited.wait()
            return nil
        }
        exited.wait()
        return process.terminationStatus == 0 || (allowDifferences && process.terminationStatus == 1) ? data : nil
    }

    private static func relative(_ file: URL, to root: URL) -> String? {
        let path = file.resolvingSymlinksInPath().path, base = root.path + "/"
        return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : nil
    }

    /// Every file git would track here — tracked ones and new ones it does not ignore; nil outside a work tree.
    static func files(root: URL) -> [String]? {
        run(["ls-files", "-z", "-co", "--deduplicate", "--exclude-standard"], in: root).map { $0.split(separator: 0).map { String(decoding: $0, as: UTF8.self) } }
    }

    /// Tracked files deleted from the work tree: `files` still lists them.
    static func deletedFiles(root: URL) -> [String]? {
        run(["ls-files", "-z", "-d", "--deduplicate"], in: root).map { $0.split(separator: 0).map { String(decoding: $0, as: UTF8.self) } }
    }

    struct Move: Equatable {
        let from, to: String
        let inferred: Bool
    }

    /// Resolve a move before reading HEAD: the destination did not exist in that commit.
    static func baseline(of file: URL, root: URL, status: Status?) -> (data: Data?, move: Move?) {
        guard let path = relative(file, to: root) else { return (nil, nil) }
        func read(_ path: String) -> Data? { run(["show", "HEAD:" + path], in: root) }
        if let source = status?.originals[path] {
            return (read(source), Move(from: source, to: path, inferred: false))
        }
        let absolute = root.path + "/" + path
        if status?.mark(of: absolute) != "?", let data = read(path) { return (data, nil) }
        // A standalone editor has no sidebar status. Ask only if the current path was missing.
        guard let state = status ?? Git.status(root: root) else { return (nil, nil) }
        if let source = state.originals[path] {
            return (read(source), Move(from: source, to: path, inferred: false))
        }
        // Before staging, Git reports a deletion and an untracked path. Only compare the
        // open file, and only against a unique same-name deletion with very similar text.
        guard state.mark(of: absolute) == "?", !state.isIgnored(absolute) else { return (nil, nil) }
        let suffix = "/" + file.lastPathComponent
        let deleted = state.files.keys.lazy.filter { $0.hasSuffix(suffix) && state.files[$0] == "D" }.prefix(2)
        let limit = 1 << 20
        guard deleted.count == 1, let old = deleted.first else { return (nil, nil) }
        let source = String(old.dropFirst(root.path.count + 1))
        guard let now = try? DocumentFile.read(file, limit: limit),
              let before = run(["show", "HEAD:" + source], in: root, limit: limit),
              before.count <= limit, similarText(before, now) else { return (nil, nil) }
        return (before, Move(from: source, to: path, inferred: true))
    }

    private static func similarText(_ old: Data, _ new: Data) -> Bool {
        guard !old.isEmpty, !old.contains(0), !new.contains(0) else { return false }
        if old == new { return true }
        let threshold = max(old.count, new.count) * 4 / 5
        guard min(old.count, new.count) >= threshold else { return false }
        var counts = [Data: Int]()
        for line in old.split(separator: 10) { counts[line, default: 0] += 1 }
        var shared = 0, matches = 0
        for line in new.split(separator: 10) where counts[line, default: 0] > 0 {
            counts[line, default: 0] -= 1
            shared += line.count + 1
            matches += 1
        }
        return matches >= 3 && shared >= threshold
    }

    static func status(root: URL) -> Status? {
        // "matching": an ignored folder is named and not walked. Plain --ignored goes through all of node_modules
        // to see whether the folders in it are ignored whole — seconds, with every other question to git waiting behind it.
        guard let data = run(["status", "--porcelain=v1", "-z", "--ignored=matching"], in: root) else { return nil }
        var status = Status()
        var entries = data.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }[...]
        while let entry = entries.popFirst() {
            guard entry.count > 3 else { continue }
            let code = entry.prefix(2), name = String(entry.dropFirst(3))
            if code.contains("R") || code.contains("C") {
                guard let source = entries.popFirst() else { return nil }
                if code.contains("R") { status.originals[name] = source }
            }
            let path = root.path + "/" + (name.hasSuffix("/") ? String(name.dropLast()) : name)
            if code == "!!" { status.ignored.insert(path); continue }   // not a change: it only reads paler in the tree
            let unmerged = code.contains("U") || code == "AA" || code == "DD"
            if name.hasSuffix("/") {
                status.untrackedFolders.append(path)
            } else {
                status.files[path] = code == "??" ? "?" : unmerged ? "U" : code.contains("A") ? "A" : code.contains("R") ? "R"
                    : code.contains("D") ? "D" : "M"
            }
            let kind: Character = name.hasSuffix("/") || code == "??" || (code.contains("A") && !unmerged && !code.contains("D")) ? "A" : "M"
            status.markFolders(above: path, as: kind, root: root.path)
        }
        return status
    }

    struct Checkout: Equatable {
        let root: URL
        let name: String
        let linked: Bool
        let detached: Bool
    }

    static func checkout(root: URL) -> Checkout? {
        func line(_ url: URL) -> String? {
            guard let data = try? DocumentFile.read(url, limit: 8192) else { return nil }
            return String(data: data, encoding: .utf8)
        }
        var git = root.appendingPathComponent(".git")
        var linked = false
        // In a linked work tree .git is a file naming the real directory.
        if let pointer = line(git), pointer.hasPrefix("gitdir:") {
            let path = pointer.dropFirst(7).trimmingCharacters(in: .whitespacesAndNewlines)
            git = path.hasPrefix("/") ? URL(fileURLWithPath: path, isDirectory: true) : root.appendingPathComponent(path, isDirectory: true)
            // A submodule also has a gitfile, but only a linked checkout has a commondir.
            linked = FileManager.default.fileExists(atPath: git.appendingPathComponent("commondir").path)
        }
        guard let head = line(git.appendingPathComponent("HEAD")) else { return nil }
        let text = head.trimmingCharacters(in: .whitespacesAndNewlines)
        let branchPrefix = "ref: refs/heads/"
        let detached = !text.hasPrefix(branchPrefix)
        let name = detached ? String(text.prefix(7)) : String(text.dropFirst(branchPrefix.count))
        return Checkout(root: root, name: name, linked: linked, detached: detached)
    }

    static func worktrees(root: URL, request: Request? = nil) -> [Checkout] {
        // A regular checkout without a worktrees directory needs no additional Git process.
        let git = root.appendingPathComponent(".git")
        var directory: ObjCBool = false
        if FileManager.default.fileExists(atPath: git.path, isDirectory: &directory), directory.boolValue,
           !FileManager.default.fileExists(atPath: git.appendingPathComponent("worktrees").path) { return [] }
        guard let data = run(["worktree", "list", "--porcelain", "-z"], in: root, request: request) else { return [] }
        return parseWorktrees(data).filter {
            FileManager.default.fileExists(atPath: $0.root.appendingPathComponent(".git").path)
        }
    }

    static func parseWorktrees(_ data: Data) -> [Checkout] {
        var result = [Checkout]()
        var path: String?, head: String?, branch: String?
        var main = true, detached = false
        for field in data.split(separator: 0, omittingEmptySubsequences: false) {
            if field.isEmpty {
                if let path, !path.isEmpty, let name = branch ?? (detached ? head : nil), !name.isEmpty {
                    result.append(Checkout(root: URL(fileURLWithPath: path, isDirectory: true),
                                           name: name, linked: !main, detached: detached))
                }
                main = false
                path = nil
                branch = nil
                head = nil
                detached = false
                continue
            }
            guard let line = String(data: field, encoding: .utf8) else { continue }
            if line.hasPrefix("worktree /") { path = String(line.dropFirst("worktree ".count)) }
            else if line.hasPrefix("branch refs/heads/") { branch = String(line.dropFirst("branch refs/heads/".count)) }
            else if line.hasPrefix("HEAD ") { head = String(line.dropFirst(5).prefix(7)) }
            else if line == "detached" { detached = true }
        }
        return result
    }
}

/// Which lines of `new` differ from `old`, as the gutter shows it.
enum LineDiff {
    /// Per line of `new`: 0 same, 1 modified, 2 added, plus these flags where lines of `old` are gone.
    static let deletedAbove: UInt8 = 4, deletedBelow: UInt8 = 8
    static let kind: UInt8 = 3

    /// Lines old.lowerBound..<old.upperBound of the old text became new.lowerBound..<new.upperBound of the new.
    struct Hunk { var old: Range<Int>, new: Range<Int> }

    static func marks(old: TextLines, new: TextLines) -> [UInt8] {
        var marks = [UInt8](repeating: 0, count: new.count)
        for h in hunks(old: old, new: new) {
            if !h.new.isEmpty {
                for line in h.new { marks[line] = h.old.isEmpty ? 2 : 1 }
            } else if h.new.lowerBound < new.count {
                marks[h.new.lowerBound] |= deletedAbove
            } else if !new.isEmpty {
                marks[new.count - 1] |= deletedBelow
            }
        }
        return marks
    }

    /// Where a line of the old text is in the new one: itself moved along, or where its hunk begins.
    static func follow(_ line: Int, _ hunks: [Hunk]) -> Int {
        var shift = 0
        for h in hunks {
            if line < h.old.lowerBound { break }
            if line < h.old.upperBound { return h.new.lowerBound }
            shift = h.new.upperBound - h.old.upperBound
        }
        return line + shift
    }

    static func hunks(old: TextLines, new: TextLines) -> [Hunk] {
        var hunks = [Hunk]()
        let shorter = min(old.count, new.count)
        var p = 0, s = 0
        while p < shorter && old[p] == new[p] { p += 1 }
        while s < shorter - p && old[old.count - 1 - s] == new[new.count - 1 - s] { s += 1 }
        // What is left between the common ends, each distinct line as a number.
        var ids = [[UInt16]: Int32]()
        func number(_ l: [UInt16]) -> Int32 {
            if let id = ids[l] { return id }
            ids[l] = Int32(ids.count)
            return Int32(ids.count - 1)
        }
        let a = old[p..<(old.count - s)].map(number), b = new[p..<(new.count - s)].map(number)
        let (keepA, keepB) = common(a, b)
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, j < b.count, keepA[i], keepB[j] { i += 1; j += 1; continue }
            let fromA = i, fromB = j
            while i < a.count && !keepA[i] { i += 1 }
            while j < b.count && !keepB[j] { j += 1 }
            hunks.append(Hunk(old: (p + fromA)..<(p + i), new: (p + fromB)..<(p + j)))
        }
        return hunks
    }

    /// Myers' diff: which elements of a and of b belong to a longest common subsequence. Past `limit`
    /// differences it gives up and calls everything different — a rewritten file needs no finer answer.
    private static func common(_ a: [Int32], _ b: [Int32], limit: Int = 1500) -> ([Bool], [Bool]) {
        let n = a.count, m = b.count
        var keepA = [Bool](repeating: false, count: n), keepB = [Bool](repeating: false, count: m)
        guard n > 0, m > 0 else { return (keepA, keepB) }
        let maxD = min(n + m, limit), offset = maxD + 1
        var v = [Int32](repeating: 0, count: 2 * maxD + 3)
        var trace = [[Int32]]()   // v as each round found it, k from -d-1 to d+1
        for d in 0...maxD {
            trace.append(Array(v[(offset - d - 1)...(offset + d + 1)]))
            for k in stride(from: -d, through: d, by: 2) {
                var x = k == -d || (k != d && v[offset + k - 1] < v[offset + k + 1]) ? Int(v[offset + k + 1]) : Int(v[offset + k - 1]) + 1
                var y = x - k
                while x < n && y < m && a[x] == b[y] { x += 1; y += 1 }
                v[offset + k] = Int32(x)
                guard x >= n && y >= m else { continue }
                // Walk the rounds back; every diagonal step is a line both sides share.
                var bx = n, by = m
                for d in stride(from: d, to: 0, by: -1) {
                    let prev = trace[d], k = bx - by
                    func at(_ k: Int) -> Int { Int(prev[k + d + 1]) }
                    let from = k == -d || (k != d && at(k - 1) < at(k + 1)) ? k + 1 : k - 1
                    let px = at(from), py = px - from
                    while bx > px && by > py { bx -= 1; by -= 1; keepA[bx] = true; keepB[by] = true }
                    bx = px; by = py
                }
                while bx > 0 && by > 0 { bx -= 1; by -= 1; keepA[bx] = true; keepB[by] = true }
                return (keepA, keepB)
            }
        }
        return (keepA, keepB)
    }
}
