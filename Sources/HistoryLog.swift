import Foundation

extension Git {
    struct Reference: Hashable, Sendable {
        enum Kind: Sendable { case local, remote, tag }
        let kind: Kind, name: String, id: String
    }

    /// Keep a stable set of tips for pagination, searches and the chevrons in Review.
    struct HistoryRefs: Sendable {
        let head: String?
        let refs: [Reference]
        let tips: [String]
        let labels: [String: [Reference]]

        init?(root: URL, request: Request) {
            let format = "--format=%(refname)%00%(objecttype)%00%(objectname)%00%(*objecttype)%00%(*objectname)%00%(symref)"
            guard let data = Git.run(["for-each-ref", format, "refs/heads", "refs/remotes", "refs/tags"], in: root, request: request) else { return nil }
            let head = Git.run(["rev-parse", "--verify", "HEAD"], in: root, request: request)
                .map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .newlines) }
            var refs = [Reference]()
            for line in data.split(separator: 10) {
                let fields = line.split(separator: 0, omittingEmptySubsequences: false)
                guard fields.count == 6, fields[5].isEmpty else { continue }
                let path = fields[0].split(separator: 47, maxSplits: 2)
                guard path.count == 3 else { continue }
                let kind: Reference.Kind
                switch String(decoding: path[1], as: UTF8.self) {
                case "heads": kind = .local
                case "remotes": kind = .remote
                case "tags": kind = .tag
                default: continue
                }
                let type = fields[3].isEmpty ? 1 : 3
                guard String(decoding: fields[type], as: UTF8.self) == "commit" else { continue }
                refs.append(Reference(kind: kind, name: String(decoding: path[2], as: UTF8.self),
                                      id: String(decoding: fields[type + 1], as: UTF8.self)))
            }
            self.head = head
            self.refs = refs
            labels = Dictionary(grouping: refs, by: \.id)
            var seen = Set<String>()
            tips = ([head].compactMap { $0 } + refs.map(\.id)).filter { seen.insert($0).inserted }
        }
    }

    struct HistoryFilter: Sendable {
        enum Kind: Int, Sendable { case all, merges, nonMerges }
        var author = "", path = "", kind = Kind.all, firstParent = false
        var narrowed: Bool { !author.isEmpty || !path.isEmpty || kind != .all }
        var arguments: [String] {
            var args = ["--date-order", "--fixed-strings", "--regexp-ignore-case"]
            if firstParent { args.append("--first-parent") }
            if kind == .merges { args.append("--merges") }
            if kind == .nonMerges { args.append("--no-merges") }
            if !author.isEmpty { args.append("--author=" + author) }
            return args
        }
        var paths: [String] { path.isEmpty ? ["--"] : ["--", ":(literal)" + path] }
    }

    static let historyPage = 100

    static func history(_ root: URL, tips: [String], query: String, filter: HistoryFilter = .init(),
                        skip: Int, limit: Int = historyPage + 1, request: Request? = nil) -> [Commit]? {
        guard !tips.isEmpty else { return [] }
        var args = ["log", "-z", "--format=%H%x00%P%x00%ci%x00%ct%x00%an%x00%s", "--no-color", "--no-show-signature",
                    "--encoding=UTF-8", "--skip=\(skip)", "-n", String(limit)]
        var revisions = tips
        var positionInLog: Int?
        if !query.isEmpty, (4...64).contains(query.count), query.allSatisfy(\.isHexDigit),
           let id = run(["rev-parse", "--verify", query.lowercased() + "^{commit}"], in: root, request: request)
            .map({ String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .newlines) }),
           id.hasPrefix(query.lowercased()),
           let index = position(of: id, tips: tips, root: root, filter: filter, request: request) {
            if !filter.narrowed && !filter.firstParent { positionInLog = index }
            args += ["--no-walk", id, "--"]
            revisions = []
        } else {
            args += filter.arguments
            if !query.isEmpty { args.append("--grep=" + query) }
            args += ["--stdin"] + filter.paths
        }
        guard let log = run(args, in: root, revisions: revisions, request: request) else { return nil }
        var records = log.split(separator: 0, omittingEmptySubsequences: false)[...]
        var commits = [Commit]()
        let unfiltered = query.isEmpty && !filter.narrowed && !filter.firstParent
        while records.count >= 6 {
            let fields = records.prefix(6).map { String(decoding: $0, as: UTF8.self) }
            commits.append(Commit(id: fields[0], parents: fields[1].split(separator: " ").map(String.init),
                                  date: String(fields[2].prefix(10)), time: String(fields[2].dropFirst(11).prefix(5)),
                                  timestamp: Date(timeIntervalSince1970: Double(fields[3]) ?? 0), author: fields[4], subject: fields[5],
                                  position: unfiltered ? skip + commits.count : positionInLog))
            records = records.dropFirst(6)
        }
        return commits
    }

    static func neighbors(of commit: Commit, tips: [String], root: URL) -> (older: Commit?, newer: Commit?) {
        guard let index = commit.position ?? position(of: commit.id, tips: tips, root: root),
              let page = history(root, tips: tips, query: "", skip: max(0, index - 1), limit: 3),
              let row = page.firstIndex(where: { $0.id == commit.id }) else { return (nil, nil) }
        return (row + 1 < page.count ? page[row + 1] : nil, row > 0 ? page[row - 1] : nil)
    }

    private static func position(of id: String, tips: [String], root: URL, filter: HistoryFilter = .init(), request: Request? = nil) -> Int? {
        let target = Data(id.utf8)
        var skip = 0, count = 512
        while let data = run(["rev-list", "--skip=\(skip)", "-n", String(count)] + filter.arguments + ["--stdin"] + filter.paths,
                             in: root, revisions: tips, request: request) {
            if let match = data.range(of: target) { return skip + match.lowerBound / (target.count + 1) }
            if data.count < count * (target.count + 1) { break }
            skip += count
            count = min(count * 2, 65536)
        }
        return nil
    }
}
