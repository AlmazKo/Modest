import Foundation

/// One file or folder of the open directory. Children are read when the folder is first expanded.
final class FileNode {
    let url: URL
    let isDirectory: Bool
    private(set) var children: [FileNode]?

    /// All nodes in one tree share its current ignore rules. Workers receive a value snapshot.
    final class Filter {
        var leftOut: Git.Status?
        var only: Git.Status?   // set: nothing but what changed is listed
        var showHidden = true
    }
    let filter: Filter
    static let compactDepth = 32

    init(url: URL, isDirectory: Bool, filter: Filter = Filter(), name: String? = nil) {
        self.filter = filter
        self.url = url
        self.name = name ?? url.lastPathComponent
        self.isDirectory = isDirectory
    }

    let name: String
    private(set) var size: Int64?
    private(set) var modified: Date?
    /// As git names it: symlinks in the way resolved.
    lazy var path = url.resolvingSymlinksInPath().path

    private static let skipped: Set<String> = [".git", ".DS_Store"]

    /// Foreground reads and background scans share filtering, sorting and identity rules.
    func load() -> [FileNode] {
        let scan = Self.scan(url, path: path, leftOut: filter.leftOut, only: filter.only, compact: false, showHidden: filter.showHidden)
        install(scan)
        return children ?? []
    }

    var loaded: [FileNode] { children ?? load() }

    /// What a folder holds, as read off the main thread: a big folder takes long enough to list that the
    /// window must not wait for it. `chains`: of its folders, those that hold one folder and nothing else,
    /// read as well, and so on down — what the tree shows as one row.
    struct Scan {
        struct Entry { let url: URL, name: String, isDirectory: Bool, size: Int64?, modified: Date? }
        var entries = [Entry]()
        var chains = [String: Scan]()
        var checkedChains = false
    }

    /// Any thread. `path` is the folder's as git names it; `leftOut` what is not to be listed, `only` what alone is.
    static func scan(_ url: URL, path: String, leftOut: Git.Status?, only: Git.Status? = nil, compact: Bool, showHidden: Bool = true, depth: Int = 0) -> Scan {
        if Trace.mode == "tree" { Trace.mark("tree list \(url.path)") }
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let options: FileManager.DirectoryEnumerationOptions = showHidden ? [] : .skipsHiddenFiles
        let urls = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: options)) ?? []
        var scan = Scan()
        func lists(_ name: String, in folder: String) -> Bool {
            !skipped.contains(name) && leftOut?.isIgnored(folder + "/" + name) != true && only?.touches(folder + "/" + name) != false
        }
        let properties = Set(keys)
        scan.entries.reserveCapacity(urls.count)
        for u in urls {
            // Extract the name once. Doing it in the sort comparator dominates large listings.
            let name = u.lastPathComponent
            guard lists(name, in: path) else { continue }
            let values = try? u.resourceValues(forKeys: properties)
            let isDir = values?.isDirectory ?? false
            scan.entries.append(.init(url: u, name: name, isDirectory: isDir,
                                      size: isDir ? nil : values?.fileSize.map(Int64.init), modified: isDir ? nil : values?.contentModificationDate))
        }
        scan.entries.sort {
            $0.isDirectory != $1.isDirectory ? $0.isDirectory : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        guard compact, depth < compactDepth else { return scan }
        scan.checkedChains = true
        for entry in scan.entries where entry.isDirectory {
            let name = entry.name, below = path + "/" + name
            guard singleFolder(entry.url, showHidden: showHidden, includes: { lists($0, in: below) }) else { continue }
            let sub = FileNode.scan(entry.url, path: below, leftOut: leftOut, only: only, compact: true, showHidden: showHidden, depth: depth + 1)
            if sub.entries.count == 1, sub.entries[0].isDirectory { scan.chains[name] = sub }
        }
        return scan
    }

    /// Compaction is impossible as soon as we see a file or a second visible child.
    private static func singleFolder(_ url: URL, showHidden: Bool, includes: (String) -> Bool) -> Bool {
        if Trace.mode == "tree" { Trace.mark("tree peek \(url.path)") }
        var options: FileManager.DirectoryEnumerationOptions = [.skipsSubdirectoryDescendants]
        if !showHidden { options.insert(.skipsHiddenFiles) }
        guard let items = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: options) else { return false }
        var found = false
        for case let child as URL in items where includes(child.lastPathComponent) {
            guard !found, (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return false }
            found = true
        }
        return found
    }

    /// Main thread: makes the scan this folder's children, keeping the nodes that are still there.
    func install(_ scan: Scan) {
        let known = Dictionary((children ?? []).map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        children = scan.entries.map { e in
            let name = e.name
            let node = known[name].flatMap { $0.isDirectory == e.isDirectory ? $0 : nil } ?? FileNode(url: e.url, isDirectory: e.isDirectory, filter: filter, name: name)
            node.size = e.size
            node.modified = e.modified
            node.peeked = scan.checkedChains
            if node.isDirectory, let sub = scan.chains[name] { node.install(sub) }
            return node
        }
    }

    /// The scan that listed this folder looked into it too: unread, it is no link of a chain.
    private var peeked = false
    /// Set on the folder that stands for a chain of them: their names from the first down, "src/main/java".
    private(set) var chain: String?

    /// The folder that is all this one holds, if that is so. A folder not read yet is only peeked into, and
    /// read only when the peek finds a single folder and nothing else. The others stay out of later refreshes.
    var soleFolder: FileNode? {
        if children == nil {
            if peeked { return nil }
            guard Self.singleFolder(url, showHidden: filter.showHidden, includes: { name in
                !Self.skipped.contains(name) && filter.leftOut?.isIgnored(path + "/" + name) != true
                    && filter.only?.touches(path + "/" + name) != false
            }) else { return nil }
        }
        return loaded.count == 1 && loaded[0].isDirectory ? loaded[0] : nil
    }

    /// What the tree lists in this folder: with folders compacted, a chain of folders that hold one folder
    /// each is stood for by the last of them.
    func listed(compact: Bool) -> [FileNode] {
        guard compact else { return loaded }
        return loaded.map { child in
            guard child.isDirectory else { return child }
            var node = child, depth = 0, names = child.name
            while node.isDirectory, depth < Self.compactDepth, let next = node.soleFolder { node = next; depth += 1; names += "/" + next.name }
            node.chain = depth > 0 ? names : nil
            return node
        }
    }

    /// Re-reads this folder and every folder below it that was already read; adds to `changed` the folders
    /// that no longer hold the same entries in the same order.
    func refresh(_ changed: inout [FileNode]) {
        guard let before = children else { return }
        let now = load()
        if !now.elementsEqual(before, by: ===) { changed.append(self) }
        for child in now where child.isDirectory { child.refresh(&changed) }
    }
}
