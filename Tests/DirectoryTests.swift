import XCTest
@testable import Modest

final class DirectoryTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try fm.removeItem(at: root) }
    }

    @discardableResult
    private func write(_ relative: String, _ text: String = "") throws -> URL {
        let file = root.appendingPathComponent(relative)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        return file
    }

    func testConfinedReaderPinsDirectoryAndRejectsOversizeOrRedirectedFiles() throws {
        let folder = root.appendingPathComponent("assets")
        try write("assets/style.css", "abc")
        let directory = try XCTUnwrap(DocumentFile.Directory(folder))
        XCTAssertThrowsError(try directory.read("style.css", limit: 2))
        XCTAssertThrowsError(try directory.read("../outside", limit: 100))
        let moved = root.appendingPathComponent("old")
        try fm.moveItem(at: folder, to: moved)
        try write("assets/style.css", "new")
        try fm.createSymbolicLink(at: moved.appendingPathComponent("redirect"), withDestinationURL: folder)
        XCTAssertEqual(try directory.read("style.css", limit: 3), Data("abc".utf8))
        XCTAssertThrowsError(try directory.read("redirect/style.css", limit: 100))
        XCTAssertThrowsError(try DocumentFile.read(folder))
    }

    func testGitAndModelProfilesRejectForkAndReplacementByAnotherExecutable() throws {
        // Use the shell as the one allowed program so the probes need no helper binary.
        let shell = "/bin/bash"
        let assets = try XCTUnwrap(DocumentFile.canonical(root.path))
        let profiles = [(Git.profile, ["GIT=" + shell]),
                        (ModelProcess.profile, ["BIN=" + shell, "APP=/bin", "FILE=" + shell, "ASSETS=" + assets])]
        for (profile, parameters) in profiles {
            for probe in ["exit 0", "exec /usr/bin/true", "(exit 0) & wait $!"] {
                let process = Process(), out = Pipe()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
                process.arguments = parameters.flatMap { ["-D", $0] } +
                    ["-p", profile, shell, "--noprofile", "--norc", "-c", "echo ready; " + probe]
                process.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "C"]
                process.currentDirectoryURL = root
                process.standardOutput = out
                process.standardError = FileHandle.nullDevice
                try process.run()
                process.waitUntilExit()
                XCTAssertEqual(out.fileHandleForReading.readDataToEndOfFile(), Data("ready\n".utf8), probe)
                XCTAssertEqual(process.terminationReason, .exit)
                XCTAssertEqual(process.terminationStatus == 0, probe == "exit 0", probe)
            }
        }
    }

    @MainActor func testWorktreePathsStayRelativeToThePrimaryDirectoryParent() {
        let paths = ["/dev/src/app", "/dev/src/other", "/dev/src/group/topic", "/dev/src-old/app", "/tmp/checkout"]
        let entries = paths.enumerated().map { index, path in
            Git.Checkout(root: URL(fileURLWithPath: path, isDirectory: true), name: "test", linked: index != 0, detached: false)
        }
        let base = WorktreeMenu.baseDirectory(entries)
        XCTAssertEqual(base.path, "/dev/src")
        let titles = entries.map {
            WorktreeMenu.directoryTitle($0.root, relativeTo: base, repeated: $0.root.lastPathComponent == "app",
                                        current: $0.root.path == "/dev/src-old/app", width: 300).string
        }
        XCTAssertEqual(titles, ["app", "other", "group/topic", "../src-old/app", "../../tmp/checkout"])
        XCTAssertEqual(WorktreeMenu.baseDirectory(Array(entries[1...3])).path, "/dev")
    }

    @MainActor func testWorktreeBranchKeepsTheFeatureNameWhenSpaceIsLimited() {
        let branch = "feature/editor/navigation"
        XCTAssertEqual(WorktreeMenu.branchTitle(branch, current: true, width: 300).string, branch)
        XCTAssertEqual(WorktreeMenu.branchTitle(branch, current: false, width: 110).string, "…/navigation")
        XCTAssertEqual(WorktreeMenu.branchTitle("main", current: false, width: 110).string, "main")
    }

    @MainActor func testWorktreeMenuKeepsDistinctParentWhenShorteningAPath() {
        let root = URL(fileURLWithPath: "/dev/long-directory-name/worktrees/topic/app", isDirectory: true)
        let base = URL(fileURLWithPath: "/dev", isDirectory: true)
        let title = WorktreeMenu.directoryTitle(root, relativeTo: base, repeated: true, current: false, width: 100)
        XCTAssertEqual(title.string, "…/topic/app")
        let outside = WorktreeMenu.directoryTitle(root, relativeTo: base.appendingPathComponent("src"),
                                                  repeated: true, current: false, width: 100)
        XCTAssertEqual(outside.string, "../…/topic/app")
    }

    func testWorktreeListKeepsGitOrderPathsAndFullBranchNames() {
        let fields = ["worktree /Users/dev/My App", "HEAD abcdef0123", "branch refs/heads/release/255", "",
                      "worktree /Users/dev/line\nbreak", "HEAD 9876543210", "branch refs/heads/feature/editor/search", "locked away", "",
                      "worktree /Users/dev/review", "HEAD a13ed7bfe5", "detached", "", ""]
        let entries = Git.parseWorktrees(Data(fields.joined(separator: "\0").utf8))
        XCTAssertEqual(entries.map(\.name), ["release/255", "feature/editor/search", "a13ed7b"])
        XCTAssertEqual(entries.map(\.linked), [false, true, true])
        XCTAssertEqual(entries.map(\.detached), [false, false, true])
        XCTAssertEqual(entries.map(\.root.path), ["/Users/dev/My App", "/Users/dev/line\nbreak", "/Users/dev/review"])
    }

    func testBareMainDoesNotTurnFirstLinkedCheckoutIntoMain() {
        let fields = ["worktree /repo.git", "bare", "", "worktree /feature", "HEAD 12345678",
                      "branch refs/heads/feature", "", "worktree /broken", "HEAD 45678901", "", ""]
        let entries = Git.parseWorktrees(Data(fields.joined(separator: "\0").utf8))
        XCTAssertEqual(entries.map(\.name), ["feature"])
        XCTAssertEqual(entries.map(\.linked), [true])
    }

    func testGitfileNeedsCommonDirectoryForWorktreeBadge() throws {
        try write("metadata/HEAD", "ref: refs/heads/feature/ui\n")
        try write(".git", "gitdir: metadata\n")
        XCTAssertEqual(Git.checkout(root: root)?.linked, false)
        try write("metadata/commondir", "../..\n")
        XCTAssertEqual(Git.checkout(root: root)?.linked, true)
        XCTAssertEqual(Git.checkout(root: root)?.name, "feature/ui")
        try write("metadata/HEAD", "1234567890123456789012345678901234567890\n")
        XCTAssertEqual(Git.checkout(root: root)?.name, "1234567")
        XCTAssertEqual(Git.checkout(root: root)?.detached, true)
    }

    func testGitSandboxCanReadButCannotWriteConfiguration() throws {
        let config = try write("sample.config", "[test]\nvalue = original\n")
        let command = ["config", "--file", config.path, "test.value"]
        XCTAssertEqual(Git.run(command, in: root), Data("original\n".utf8))
        XCTAssertNil(Git.run(command + ["changed"], in: root))
        XCTAssertEqual(Git.run(command, in: root), Data("original\n".utf8))
    }

    func testCancellingHistoryStopsItsProcessAndPreventsFurtherCommands() throws {
        let request = Git.Request()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["10"]
        let stopped = expectation(description: "Running command terminated")
        process.terminationHandler = { _ in stopped.fulfill() }
        try request.start(process)
        XCTAssertTrue(process.isRunning)
        request.cancel()
        wait(for: [stopped], timeout: 2)
        XCTAssertFalse(process.isRunning)
        request.finish()
        XCTAssertThrowsError(try request.start(Process())) { XCTAssertTrue($0 is CancellationError) }
    }

    func testDeepChainIsBoundedButAllLevelsRemainReachable() throws {
        let parts = (0..<96).map { "dir-\($0)" }
        let relative = (parts + ["leaf.txt"]).joined(separator: "/")
        try write(relative, "leaf")
        XCTAssertEqual(ProjectFiles.walk(root), [relative])
        let node = FileNode(url: root, isDirectory: true)
        node.install(FileNode.scan(root, path: node.path, leftOut: nil, compact: true))
        var current = node
        var traversed = [String]()
        while current.isDirectory {
            let entries = current.listed(compact: true)
            XCTAssertEqual(entries.count, 1)
            current = try XCTUnwrap(entries.first)
            let names = (current.chain ?? current.name).split(separator: "/").map(String.init)
            XCTAssertLessThanOrEqual(names.count, FileNode.compactDepth + 1)
            traversed += names
            guard traversed.count <= parts.count + 1 else { return XCTFail("Folder cycle") }
        }
        XCTAssertEqual(traversed, parts + ["leaf.txt"])
        XCTAssertEqual(try DocumentFile.read(current.url), Data("leaf".utf8))
    }

    func testHiddenGeneratedAndPackageFolders() throws {
        for name in [".git", ".hidden", "build", "node_modules", "vendor", "target", "Sample.app/Contents"] {
            try write("\(name)/skip.txt")
        }
        try write(".DS_Store")
        try write("visible.txt")
        XCTAssertEqual(ProjectFiles.walk(root), ["visible.txt"])
        let names = FileNode(url: root, isDirectory: true).loaded.map(\.name)
        XCTAssertTrue(names.contains(".hidden"))
        XCTAssertTrue(names.contains("build"))
        XCTAssertFalse(names.contains(".git"))
        XCTAssertFalse(names.contains(".DS_Store"))
    }

    func testHiddenAndIgnoredTreeFiltersAreIndependent() throws {
        for name in [".env", ".config/settings", "generated", "visible", ".secret"] { try write(name) }
        let node = FileNode(url: root, isDirectory: true)
        var status = Git.Status()
        status.ignored = [node.path + "/generated", node.path + "/.secret"]
        for hidden in [false, true] {
            for ignored in [false, true] {
                node.filter.showHidden = hidden
                node.filter.leftOut = ignored ? nil : status
                var expected: Set<String> = ["visible"]
                if hidden { expected.formUnion([".env", ".config"]) }
                if ignored { expected.insert("generated") }
                if hidden && ignored { expected.insert(".secret") }
                var changed = [FileNode]()
                node.refresh(&changed)
                XCTAssertEqual(Set(node.loaded.map(\.name)), expected)
            }
        }
    }

    func testHiddenFilesAffectCompactFolderChains() throws {
        try write("src/.env")
        try write("src/main/file")
        let node = FileNode(url: root, isDirectory: true)
        node.filter.showHidden = false
        node.install(FileNode.scan(root, path: node.path, leftOut: nil, compact: true, showHidden: false))
        XCTAssertEqual(node.listed(compact: true).first?.chain, "src/main")
        node.filter.showHidden = true
        var changed = [FileNode]()
        node.refresh(&changed)
        XCTAssertEqual(node.listed(compact: true).first?.name, "src")
    }

    @MainActor func testHomeAndItsAncestorsUseShallowListings() {
        let home = fm.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        XCTAssertTrue(FileTreeController.isHomeOrAncestor(home.path))
        XCTAssertTrue(FileTreeController.isHomeOrAncestor(home.deletingLastPathComponent().path))
        XCTAssertTrue(FileTreeController.isHomeOrAncestor("/"))
        XCTAssertFalse(FileTreeController.isHomeOrAncestor(home.path + "/project"))
        XCTAssertFalse(FileTreeController.isHomeOrAncestor(String(home.path.dropLast())))
    }

    @MainActor func testFileAndHeadingTreesShareDisclosureLayout() throws {
        let files = FileTreeController()
        _ = files.view
        let sidebar = try XCTUnwrap(files.outlineForSnapshot as? TreeOutlineView)
        let headings = OutlineController()
        headings.show(MarkdownOutline.headings(TextBuffer(string: "# One\n## Two\n### Three").lines), caretLine: 0)
        let outline = try XCTUnwrap(headings.tableForSnapshot as? TreeOutlineView)
        XCTAssertEqual(outline.indentationPerLevel, sidebar.indentationPerLevel)
        let parent = outline.frameOfOutlineCell(atRow: 0)
        let child = outline.frameOfOutlineCell(atRow: 1)
        XCTAssertEqual(parent.width, 22)
        XCTAssertEqual(child.midX - parent.midX, 19)
        XCTAssertEqual(child.maxX, outline.frameOfCell(atColumn: 0, row: 1).minX)
        XCTAssertTrue(outline.frameOfOutlineCell(atRow: 2).isEmpty)
        let row = try XCTUnwrap(outline.rowView(atRow: 1, makeIfNecessary: true))
        let button = try XCTUnwrap(row.subviews.first { $0.identifier == NSOutlineView.disclosureButtonIdentifier } as? NSButton)
        XCTAssertEqual(button.imagePosition, .imageOnly)
    }

    @MainActor func testTreeOptionsStartWithFileSize() {
        let items = FileTreeController.optionsMenu().items
        XCTAssertEqual(items.first?.representedObject as? String, "size")
        XCTAssertFalse(items.contains { !$0.isSeparatorItem && $0.title.isEmpty })
        XCTAssertTrue(items.contains { $0.action == #selector(AppDelegate.toggleTreeHiddenFiles(_:)) })
        XCTAssertTrue(items.contains { $0.action == #selector(AppDelegate.toggleTreeIgnoredFiles(_:)) })
    }

    func testUnusualNamesDuplicateBasenamesAndEmptyFolders() throws {
        let names = ["a b/λ/名.txt", "a b/β/名.txt", "100% #1/a,b:3.txt", "[]/🙂.json", "-dash/line\nbreak.txt"]
        for name in names { try write(name, name) }
        let empty = root.appendingPathComponent("empty")
        try fm.createDirectory(at: empty, withIntermediateDirectories: true)
        XCTAssertTrue(FileNode(url: empty, isDirectory: true).loaded.isEmpty)
        XCTAssertEqual(Set(ProjectFiles.walk(root)), Set(names))
        for name in names {
            XCTAssertEqual(try DocumentFile.read(root.appendingPathComponent(name)), Data(name.utf8))
        }
    }

    func testSymlinkCycleAndBrokenLinkNeverExpand() throws {
        try write("a/b/leaf.txt")
        try fm.createSymbolicLink(at: root.appendingPathComponent("a/b/loop"), withDestinationURL: root)
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("broken").path, withDestinationPath: "missing")
        let files = ProjectFiles.walk(root)
        XCTAssertEqual(files.filter { $0.hasSuffix("leaf.txt") }, ["a/b/leaf.txt"])
        let sub = FileNode(url: root.appendingPathComponent("a/b"), isDirectory: true)
        XCTAssertFalse(try XCTUnwrap(sub.loaded.first { $0.name == "loop" }).isDirectory)
        XCTAssertThrowsError(try DocumentFile.read(root.appendingPathComponent("broken")))
    }

    func testRefreshKeepsUnchangedNodesAndDetectsReplacementByDirectory() throws {
        let original = try write("item", "a")
        try write("unchanged", "b")
        let parent = FileNode(url: root, isDirectory: true)
        let existing = try XCTUnwrap(parent.loaded.first { $0.name == "unchanged" })
        try fm.moveItem(at: original, to: root.appendingPathComponent("renamed"))
        try write("item/child")
        var changes = [FileNode]()
        parent.refresh(&changes)
        XCTAssertTrue(changes.contains { $0 === parent })
        XCTAssertEqual(parent.loaded.first?.name, "item")
        XCTAssertEqual(parent.loaded.first?.isDirectory, true)
        XCTAssertTrue(parent.loaded.contains { $0 === existing })
        XCTAssertTrue(parent.loaded.contains { $0.name == "renamed" })
        changes.removeAll()
        parent.refresh(&changes)
        XCTAssertTrue(changes.isEmpty)
    }

    func testIgnoreRulesBelongToOneTree() throws {
        try write("src/hidden.txt")
        try write("src/visible.txt")
        let first = FileNode(url: root, isDirectory: true)
        let second = FileNode(url: root, isDirectory: true)
        var status = Git.Status()
        status.ignored = [first.path + "/src/hidden.txt"]
        first.filter.leftOut = status
        XCTAssertEqual(first.loaded.first?.loaded.map(\.name), ["visible.txt"])
        XCTAssertEqual(second.loaded.first?.loaded.map(\.name), ["hidden.txt", "visible.txt"])
        first.filter.leftOut = nil
        var changes = [FileNode]()
        first.refresh(&changes)
        XCTAssertEqual(first.loaded.first?.loaded.count, 2)
    }

    func testPartialScanAndForegroundLoadAgree() throws {
        for file in ["dir2/file", "dir10/file", "a", "foo10", "foo2"] { try write(file) }
        let parent = FileNode(url: root, isDirectory: true)
        let scan = FileNode.scan(root, path: parent.path, leftOut: nil, compact: false)
        parent.install(scan)
        let nodes = parent.loaded
        XCTAssertEqual(nodes.map(\.name), ["dir2", "dir10", "a", "foo2", "foo10"])
        XCTAssertTrue(nodes.elementsEqual(parent.load(), by: ===))
    }

    func testGitListsEveryConflictedPathOnceAndMarksBothAddedAndDeleted() throws {
        func git(_ args: String..., input: String = "") throws -> String {
            let process = Process(), stdin = Pipe(), stdout = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", root.path] + args
            process.standardInput = stdin
            process.standardOutput = stdout
            try process.run()
            stdin.fileHandleForWriting.write(Data(input.utf8))
            try stdin.fileHandleForWriting.close()
            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        }

        _ = try git("init", "-q", "-b", "fixture")
        // Populate index stages directly, including conflicts without MERGE_HEAD.
        let paths = ["added/ours and theirs.txt": [2, 3], "deleted.txt": [1], "both.txt": [1, 2, 3],
                     "one-side.txt": [1, 2], "other-side.txt": [1, 3], "ours.txt": [2], "theirs.txt": [3]]
        let hashes = try (1...3).map { try git("hash-object", "-w", "--stdin", input: "stage \($0)") }
        var entries = ""
        for (path, stages) in paths {
            if path != "deleted.txt" { try write(path, "pending") }
            for stage in stages { entries += "100644 \(hashes[stage - 1]) \(stage)\t\(path)\n" }
        }
        _ = try git("update-index", "--index-info", input: entries)
        let repo = try XCTUnwrap(Git.root(of: root))
        let status = try XCTUnwrap(Git.status(root: repo))
        for name in paths.keys { XCTAssertEqual(status.mark(of: repo.path + "/" + name), "U", name) }
        XCTAssertEqual(status.folderMark(of: repo.path + "/added"), "M")
        XCTAssertEqual(Git.files(root: repo)?.sorted(), paths.keys.sorted())
        XCTAssertEqual(Git.deletedFiles(root: repo), ["deleted.txt"])
    }
}
