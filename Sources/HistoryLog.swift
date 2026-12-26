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
        let primary: Reference?
        let userEmail: String
        let tips: [String]
        let labels: [String: [Reference]]

        init?(root: URL, request: Request) {
            let format = "--format=%(refname)%00%(objecttype)%00%(objectname)%00%(*objecttype)%00%(*objectname)%00%(symref)"
            guard let data = Git.run(["for-each-ref", format, "refs/heads", "refs/remotes", "refs/tags"], in: root, request: request) else { return nil }
            let head = Git.run(["rev-parse", "--verify", "HEAD"], in: root, request: request)
                .map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .newlines) }
            var refs = [Reference]()
            var defaultBranch: String?
            for line in data.split(separator: 10) {
                let fields = line.split(separator: 0, omittingEmptySubsequences: false)
                guard fields.count == 6 else { continue }
                if !fields[5].isEmpty {
                    let prefix = "refs/remotes/origin/"
                    let target = String(decoding: fields[5], as: UTF8.self)
                    if String(decoding: fields[0], as: UTF8.self) == prefix + "HEAD", target.hasPrefix(prefix) {
                        defaultBranch = String(target.dropFirst(prefix.count))
                    }
                    continue
                }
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
            let names = [defaultBranch, "main", "master"].compactMap { $0 }
            primary = names.lazy.compactMap { name in
                refs.first { $0.kind == .local && $0.name == name }
                    ?? refs.first { $0.kind == .remote && $0.name == "origin/" + name }
            }.first
            userEmail = Git.run(["config", "--get", "user.email"], in: root, request: request)
                .map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            labels = Dictionary(grouping: refs, by: \.id)
            var seen = Set<String>()
            tips = ([head].compactMap { $0 } + refs.map(\.id)).filter { seen.insert($0).inserted }
        }
    }

    static let historyPage = 100

    static func history(_ root: URL, tips: [String], query: String,
                        skip: Int, limit: Int = historyPage + 1, request: Request? = nil) -> [Commit]? {
        guard !tips.isEmpty else { return [] }
        var args = ["log", "-z", "--format=%H%x00%P%x00%ci%x00%ct%x00%an%x00%ae%x00%s", "--no-color", "--no-show-signature",
                    "--encoding=UTF-8", "--skip=\(skip)", "-n", String(limit)]
        var revisions = tips
        var positionInLog: Int?
        if !query.isEmpty, (4...64).contains(query.count), query.allSatisfy(\.isHexDigit),
           let id = run(["rev-parse", "--verify", query.lowercased() + "^{commit}"], in: root, request: request)
            .map({ String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .newlines) }),
           id.hasPrefix(query.lowercased()),
           let index = position(of: id, tips: tips, root: root, request: request) {
            positionInLog = index
            args += ["--no-walk", id, "--"]
            revisions = []
        } else {
            args += ["--date-order", "--fixed-strings", "--regexp-ignore-case"]
            if !query.isEmpty { args.append("--grep=" + query) }
            args += ["--stdin", "--"]
        }
        guard let log = run(args, in: root, revisions: revisions, request: request) else { return nil }
        var records = log.split(separator: 0, omittingEmptySubsequences: false)[...]
        var commits = [Commit]()
        while records.count >= 7 {
            let fields = records.prefix(7).map { String(decoding: $0, as: UTF8.self) }
            commits.append(Commit(id: fields[0], parents: fields[1].split(separator: " ").map(String.init),
                                  date: String(fields[2].prefix(10)), time: String(fields[2].dropFirst(11).prefix(5)),
                                  timestamp: Date(timeIntervalSince1970: Double(fields[3]) ?? 0), author: fields[4],
                                  email: fields[5], subject: fields[6],
                                  position: query.isEmpty ? skip + commits.count : positionInLog))
            records = records.dropFirst(7)
        }
        return commits
    }

    static func neighbors(of commit: Commit, tips: [String], root: URL) -> (older: Commit?, newer: Commit?) {
        guard let index = commit.position ?? position(of: commit.id, tips: tips, root: root),
              let page = history(root, tips: tips, query: "", skip: max(0, index - 1), limit: 3),
              let row = page.firstIndex(where: { $0.id == commit.id }) else { return (nil, nil) }
        return (row + 1 < page.count ? page[row + 1] : nil, row > 0 ? page[row - 1] : nil)
    }

    private static func position(of id: String, tips: [String], root: URL, request: Request? = nil) -> Int? {
        let target = Data(id.utf8)
        var skip = 0, count = 512
        while let data = run(["rev-list", "--skip=\(skip)", "-n", String(count), "--date-order", "--stdin", "--"],
                             in: root, revisions: tips, request: request) {
            if let match = data.range(of: target) { return skip + match.lowerBound / (target.count + 1) }
            if data.count < count * (target.count + 1) { break }
            skip += count
            count = min(count * 2, 65536)
        }
        return nil
    }
}
