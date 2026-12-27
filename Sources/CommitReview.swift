import AppKit

/// Build the same folder scans as the working tree from Git paths, including deleted files.
/// Files are kept in outline order so Previous and Next follow the tree even across collapsed folders.
private struct CommitTree: Sendable {
    var status = Git.Status()
    var files = [Git.ReviewFile]()
    var scan = FileNode.Scan()

    init(root: URL, changes: [Git.ReviewFile]) {
        var folders = [String: Set<String>]()
        var leaves = [String: [Git.ReviewFile]]()
        let base = root.path
        for change in changes {
            let path = root.appendingPathComponent(change.path, isDirectory: false).path
            let mark = change.kind.first ?? "M"
            status.files[path] = mark
            status.markFolders(above: path, as: mark == "A" ? "A" : "M", root: base)
            var folder = (path as NSString).deletingLastPathComponent
            leaves[folder, default: []].append(change)
            while folder != base {
                let parent = (folder as NSString).deletingLastPathComponent
                guard folders[parent, default: []].insert(folder).inserted else { break }
                folder = parent
            }
        }
        func listing(_ path: String) -> FileNode.Scan {
            var result = FileNode.Scan()
            for folder in (folders[path] ?? []).sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
                let url = URL(fileURLWithPath: folder, isDirectory: true)
                result.entries.append(.init(url: url, name: url.lastPathComponent, isDirectory: true, size: nil, modified: nil))
                result.chains[url.lastPathComponent] = listing(folder)
            }
            for file in (leaves[path] ?? []).sorted(by: { $0.path.localizedStandardCompare($1.path) == .orderedAscending }) {
                let url = root.appendingPathComponent(file.path, isDirectory: false)
                result.entries.append(.init(url: url, name: url.lastPathComponent, isDirectory: false, size: file.size, modified: file.commit.timestamp))
                files.append(file)
            }
            return result
        }
        scan = listing(base)
    }
}

/// Historical revisions never become editable documents or working tree files.
@MainActor final class CommitReview: NSObject {
    private(set) var split: SplitDiff?
    private(set) var sideBySide = Settings.sideBySide
    var canSplit: Bool { loaded && image == nil && diff.patch?.rows.contains(where: { $0.old > 0 || $0.new > 0 }) == true }
    private var focusedView: NSView { image ?? split?.active ?? diff }
    private(set) var imageBar: ImageReviewBar?
    private var imageMode = ImageComparison.Mode.wipe
    private var diffTop: NSLayoutConstraint!
    private var textStats = NSAttributedString()
    var image: PictureCanvas? { imageBar?.showingSource == false ? imageBar?.canvas : nil }
    var onImageChange: (() -> Void)?
    private let root: URL
    let commits: [Git.Commit]
    let body = NSView(), diff = EditorView()
    let bottom = BottomBar(frame: .zero)
    let fileRoot: FileNode
    private(set) var status = Git.Status()
    private weak var tree: FileTreeController?
    private var nodes = [FileNode]()
    private var positions = [ObjectIdentifier: Int]()
    private var selected = -1
    var current: FileNode? { selected < 0 ? nil : nodes[selected] }
    let footer = NSView(), reference = NSButton()
    private let older = NSButton(), newer = NSButton()
    private let date = NSTextField(wrappingLabelWithString: "")
    private var olderCommit: Git.Commit?, newerCommit: Git.Commit?
    private var navigable = [Git.Commit]()
    private var displayedCommit: Git.Commit
    var onNavigate: ((Git.Commit) -> Void)?
    let caption = NSTextField(wrappingLabelWithString: "")
    private let infoButton = NSButton()
    let historyButton = RoundButton(icon: FileIcon.history, label: String(localized: .gitHistory), flat: true, showsHover: false)
    let exitReviewButton = RoundButton(icon: FileIcon.close, label: String(localized: .gitExitReview), flat: true, showsHover: false)
    let navigation = BottomBar(frame: .zero)
    private var details = [String: Git.CommitDetails]()
    private var infoDrop: Popup.Drop?
    private(set) var infoContent: Popup.Info?
    private let path = NSTextField(labelWithString: ""), stats = NSTextField(labelWithString: "")
    private let progress = NSTextField(labelWithString: "")
    private let readOnly = NSTextField(labelWithString: String(localized: .gitReadOnly))
    private let back = NSButton(), next = NSButton()
    private var files = [Git.ReviewFile]()
    private let patchQueue = DispatchQueue(label: "modest.review", qos: .userInitiated)
    private var pendingPatch: Git.Request?
    private var ticket = 0
    var onDone: (() -> Void)?
    var onSelect: (() -> Void)?
    var onTabsChanged: (() -> Void)?

    // Each reviewed path owns one tab, including when several commits touch it.
    private var openRows = [Int]()
    private var preview: Int?
    private var places = [Int: (line: Int, column: Int, top: Int)]()
    private(set) var loaded = false
    var selectedTab: Int? { openRows.firstIndex(of: selected) }
    var tabs: [TabStrip.Tab] {
        let counts = Dictionary(grouping: openRows) { files[$0].reference + "/" + nodes[$0].name }
        return openRows.map { row in
            let node = nodes[row], change = files[row]
            let hash = change.reference
            let repeated = (counts[hash + "/" + node.name]?.count ?? 0) > 1
            let detail = repeated ? node.url.deletingLastPathComponent().lastPathComponent + " · " + hash : hash
            return TabStrip.Tab(title: node.name, detail: detail, path: node.path,
                                preview: preview == row, revision: change.parts.map { $0.commit.id }.joined(separator: "\n"))
        }
    }

    func showTab(_ index: Int, pin: Bool = false) {
        guard openRows.indices.contains(index) else { return }
        select(openRows[index], pin: pin)
        body.window?.makeFirstResponder(focusedView)
    }

    func closeTabs(_ indices: [Int]) {
        let closed = Set(indices.filter(openRows.indices.contains).map { openRows[$0] })
        guard !closed.isEmpty else { return }
        let oldIndex = selectedTab ?? 0
        openRows.removeAll(where: closed.contains)
        if let preview, closed.contains(preview) { self.preview = nil }
        for row in closed { places[row] = nil }
        if openRows.isEmpty { finish() }
        else if closed.contains(selected) {
            loaded = false
            select(openRows[min(oldIndex, openRows.count - 1)], reveal: body.window != nil)
        } else { onTabsChanged?() }
    }

    init(root: URL, commits: [Git.Commit], tree: FileTreeController) {
        self.tree = tree
        fileRoot = FileNode(url: root, isDirectory: true)
        fileRoot.install(FileNode.Scan())
        self.root = root
        self.commits = commits
        displayedCommit = commits[0]
        super.init()
        diff.readOnly = true
        diff.contextMenu = { [weak self] in self?.textMenu() }
        prepareArrow(back, icon: FileIcon.previous, label: String(localized: .gitPreviousFile), action: #selector(previous), width: 21)
        prepareArrow(next, icon: FileIcon.next, label: String(localized: .gitNextFile), action: #selector(forward), width: 21)
        caption.font = .systemFont(ofSize: 12)
        caption.maximumNumberOfLines = commits.count == 1 ? 2 : 1
        caption.lineBreakMode = .byWordWrapping
        caption.cell?.truncatesLastVisibleLine = true
        caption.setContentHuggingPriority(.init(200), for: .horizontal)
        caption.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        prepareFooter(tree)
        for label in [path, stats, progress, readOnly] {
            label.font = .systemFont(ofSize: 11.5)
            label.textColor = .secondaryLabelColor
            label.cell?.usesSingleLineMode = true
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        path.lineBreakMode = .byTruncatingMiddle
        progress.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        progress.alignment = .center
        for v in [diff, bottom, path, stats, progress, back, next, readOnly] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(v)
        }
        diffTop = diff.topAnchor.constraint(equalTo: body.topAnchor)
        NSLayoutConstraint.activate([
            diffTop,
            diff.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            diff.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            diff.bottomAnchor.constraint(equalTo: bottom.topAnchor),
            bottom.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            bottom.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            bottom.heightAnchor.constraint(equalToConstant: StatusBar.height),
            back.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 6),
            back.centerYAnchor.constraint(equalTo: next.centerYAnchor),
            progress.leadingAnchor.constraint(equalTo: back.trailingAnchor),
            progress.centerYAnchor.constraint(equalTo: next.centerYAnchor),
            next.leadingAnchor.constraint(equalTo: progress.trailingAnchor),
            next.centerYAnchor.constraint(equalTo: bottom.centerYAnchor),
            path.leadingAnchor.constraint(equalTo: next.trailingAnchor, constant: 6),
            path.trailingAnchor.constraint(lessThanOrEqualTo: stats.leadingAnchor, constant: -8),
            path.centerYAnchor.constraint(equalTo: next.centerYAnchor),
            stats.centerYAnchor.constraint(equalTo: next.centerYAnchor),
            stats.trailingAnchor.constraint(equalTo: readOnly.leadingAnchor, constant: -14),
            readOnly.centerYAnchor.constraint(equalTo: next.centerYAnchor),
            readOnly.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -12)
        ])
        readOnly.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        stats.setContentHuggingPriority(.required, for: .horizontal)
        stats.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        describe(commits[0])
        showLoadingIfSlow()
    }

    private func showLoadingIfSlow() {
        let current = ticket
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, ticket == current, !loaded else { return }
            diff.showPatch(CommitDiff(note: String(localized: .gitLoading)))
        }
    }

    private func prepareArrow(_ button: NSButton, icon: NSImage, label: String, action: Selector, width: CGFloat) {
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.image = icon
        button.imagePosition = .imageOnly
        button.setAccessibilityLabel(label)
        button.target = self
        button.action = action
        button.isEnabled = false
        button.widthAnchor.constraint(equalToConstant: width).isActive = true
        button.heightAnchor.constraint(equalToConstant: 20).isActive = true
    }

    private func prepareFooter(_ tree: FileTreeController) {
        footer.translatesAutoresizingMaskIntoConstraints = false
        for view in [navigation, older, reference, newer, date, caption, infoButton, historyButton, exitReviewButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            footer.addSubview(view)
        }
        historyButton.target = tree
        historyButton.action = #selector(FileTreeController.showHistory)
        exitReviewButton.setAccessibilityHelp(String(localized: .gitExitHelp))
        exitReviewButton.target = self
        exitReviewButton.action = #selector(finish)
        infoButton.image = FileIcon.info
        infoButton.imagePosition = .imageOnly
        infoButton.contentTintColor = .secondaryLabelColor
        infoButton.setAccessibilityLabel(String(localized: .gitDetails))
        infoButton.target = self
        infoButton.action = #selector(showInfo)
        caption.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(showInfo)))
        for button in [reference, infoButton] {
            button.isBordered = false
            button.bezelStyle = .regularSquare
            button.heightAnchor.constraint(equalToConstant: 20).isActive = true
        }
        let range = commits.count > 1
        for (button, icon, label) in [(older, FileIcon.previous, String(localized: .gitPreviousCommit)), (newer, FileIcon.next, String(localized: .gitNextCommit))] {
            prepareArrow(button, icon: icon, label: label, action: #selector(navigate(_:)), width: 16)
        }
        let hash = range ? commits[commits.count - 1].short + "…" + commits[0].short : commits[0].short
        reference.attributedTitle = NSAttributedString(string: hash, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: range ? 10 : 10.5, weight: .medium),
            .foregroundColor: NSColor.controlAccentColor
        ])
        reference.cell?.lineBreakMode = .byTruncatingMiddle
        reference.setContentCompressionResistancePriority(.init(249), for: .horizontal)
        let hashWidth = reference.widthAnchor.constraint(equalToConstant: ceil(reference.attributedTitle.size().width) + 2)
        hashWidth.priority = .init(249)
        reference.target = tree
        reference.action = #selector(FileTreeController.showHistory)
        reference.setAccessibilityLabel(String(localized: .gitHistory) + ", " + hash)
        date.font = .monospacedDigitSystemFont(ofSize: range ? 9 : 10, weight: .regular)
        date.textColor = .secondaryLabelColor
        date.alignment = .right
        date.lineBreakMode = .byWordWrapping
        date.maximumNumberOfLines = 2
        date.setContentCompressionResistancePriority(.init(248), for: .horizontal)
        NSLayoutConstraint.activate([
            older.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 6),
            navigation.leadingAnchor.constraint(equalTo: footer.leadingAnchor),
            navigation.trailingAnchor.constraint(equalTo: footer.trailingAnchor),
            navigation.bottomAnchor.constraint(equalTo: footer.bottomAnchor),
            navigation.heightAnchor.constraint(equalToConstant: GitIsland.rowHeight),
            date.centerYAnchor.constraint(equalTo: navigation.centerYAnchor),
            reference.leadingAnchor.constraint(equalTo: older.trailingAnchor),
            hashWidth,
            reference.centerYAnchor.constraint(equalTo: older.centerYAnchor),
            newer.leadingAnchor.constraint(equalTo: reference.trailingAnchor),
            newer.centerYAnchor.constraint(equalTo: older.centerYAnchor),
            newer.trailingAnchor.constraint(lessThanOrEqualTo: date.leadingAnchor, constant: -3),
            date.centerYAnchor.constraint(equalTo: older.centerYAnchor),
            date.widthAnchor.constraint(greaterThanOrEqualToConstant: range ? 56 : 61),
            date.trailingAnchor.constraint(equalTo: historyButton.leadingAnchor, constant: -2),
            historyButton.trailingAnchor.constraint(equalTo: exitReviewButton.leadingAnchor, constant: -1),
            historyButton.centerYAnchor.constraint(equalTo: navigation.centerYAnchor),
            exitReviewButton.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -6),
            exitReviewButton.centerYAnchor.constraint(equalTo: navigation.centerYAnchor),
            caption.topAnchor.constraint(equalTo: footer.topAnchor, constant: 8),
            caption.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 14),
            caption.trailingAnchor.constraint(equalTo: infoButton.leadingAnchor, constant: -5),
            infoButton.widthAnchor.constraint(equalToConstant: 20),
            infoButton.centerXAnchor.constraint(equalTo: exitReviewButton.centerXAnchor),
            infoButton.centerYAnchor.constraint(equalTo: caption.centerYAnchor),
            caption.bottomAnchor.constraint(equalTo: navigation.topAnchor, constant: -8)
        ])
    }

    private func setNeighbors(_ previous: Git.Commit?, _ next: Git.Commit?) {
        olderCommit = previous
        newerCommit = next
        older.isEnabled = previous != nil
        newer.isEnabled = next != nil
    }

    @objc private func navigate(_ sender: NSButton) {
        guard let commit = sender === older ? olderCommit : newerCommit else { return }
        if commits.count == 1 { onNavigate?(commit); return }
        let row = files[selected].includes(commit) ? selected : files.firstIndex { $0.includes(commit) }
        if let row {
            select(row)
            describe(commit)
        }
    }

    var navigationSummary: String {
        [date.stringValue, olderCommit?.short ?? "-", newerCommit?.short ?? "-"].joined(separator: " | ")
    }

    private func describe(_ commit: Git.Commit) {
        displayedCommit = commit
        date.stringValue = commit.date + " " + commit.time
        if let index = navigable.firstIndex(where: { $0.id == commit.id }) {
            setNeighbors(index + 1 < navigable.count ? navigable[index + 1] : nil,
                         index > 0 ? navigable[index - 1] : nil)
        }
        let title = commit.subject.isEmpty ? String(localized: .gitMissingMessage) : commit.subject
        caption.stringValue = commits.count == 1 ? title : String(localized: .gitCommitCount(commits.count))
        caption.toolTip = details[commit.id]?.tooltip(commit.id) ?? [title, commit.author, commit.date + " " + commit.time, commit.id].joined(separator: "\n")
        caption.setAccessibilityHelp(caption.toolTip)
    }

    @objc private func showInfo() {
        if let infoDrop { infoDrop.close(); return }
        let content = Popup.Info(text: infoText(), width: 468, padding: 16)
        let drop = Popup.Drop(content: content)
        drop.onClose = { [weak self] in
            self?.infoDrop = nil
            self?.infoContent = nil
        }
        infoContent = content
        infoDrop = drop
        drop.show(under: caption.bounds, of: caption, above: true)
    }

    func closeInfo() { infoDrop?.close() }

    private func infoText() -> NSAttributedString {
        let text = NSMutableAttributedString()
        let normal = NSFont.systemFont(ofSize: 12)
        let hash = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        let row = NSMutableParagraphStyle()
        row.tabStops = [NSTextTab(textAlignment: .left, location: 84)]
        row.headIndent = 84
        row.paragraphSpacing = 4
        func field(_ label: String, _ value: String, font: NSFont? = nil, color: NSColor = .labelColor) {
            guard !value.isEmpty else { return }
            text.append(NSAttributedString(string: label + "\t", attributes: [
                .font: normal, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: row]))
            text.append(NSAttributedString(string: value + "\n", attributes: [
                .font: font ?? normal, .foregroundColor: color, .paragraphStyle: row]))
        }
        for commit in commits {
            let item = details[commit.id]
            let message = item?.message ?? commit.subject
            let lines = message.split(separator: "\n", maxSplits: 1)
            let title = lines.first.map(String.init) ?? String(localized: .gitMissingMessage)
            let head = NSMutableParagraphStyle()
            head.paragraphSpacingBefore = text.length == 0 ? 0 : 16
            head.paragraphSpacing = 9
            text.append(NSAttributedString(string: title + "\n", attributes: [
                .font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor.labelColor,
                .paragraphStyle: head]))
            if lines.count > 1 {
                let body = NSMutableParagraphStyle()
                body.lineSpacing = 2
                body.paragraphSpacing = 5
                let message = lines[1].trimmingCharacters(in: .newlines)
                text.append(NSAttributedString(string: message + "\n", attributes: [
                    .font: NSFont.systemFont(ofSize: 12.5), .foregroundColor: NSColor.labelColor, .paragraphStyle: body]))
            }
            if let item {
                field(String(localized: .gitTags), item.tags.joined(separator: "  ·  "), font: .systemFont(ofSize: 12, weight: .medium), color: .controlAccentColor)
                field(String(localized: .gitBranches), item.branches.joined(separator: "  ·  "))
                field(String(localized: .gitAuthor), item.author)
                if item.authored != item.committed { field(String(localized: .gitAuthored), item.authored) }
                if item.committer != item.author { field(String(localized: .gitCommitter), item.committer) }
                field(String(localized: .gitCommitted), item.committed)
            } else {
                field(String(localized: .gitAuthor), commit.author)
                field(String(localized: .gitCommitted), commit.date + " " + commit.time)
            }
            field(String(localized: .gitCommit), commit.id, font: hash)
            for parent in item?.parents ?? [commit.parent].compactMap({ $0 }) {
                field(String(localized: .gitParent), parent, font: hash)
            }
        }
        if text.length > 0 { text.deleteCharacters(in: NSRange(location: text.length - 1, length: 1)) }
        return text
    }

    func start(tips: [String]) {
        tree?.showReview(self)
        tree?.focus()
        // Finding a filtered row can walk a long history. Keep it off the patch queue.
        if commits.count == 1 {
            DispatchQueue.global(qos: .utility).async { [weak self, root, commit = commits[0]] in
                let pair = Git.neighbors(of: commit, tips: tips, root: root)
                DispatchQueue.main.async { [weak self] in self?.setNeighbors(pair.older, pair.newer) }
            }
        }
        DispatchQueue.global(qos: .utility).async { [weak self, root, commits] in
            let messages = Git.reviewDetails(commits, root: root)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                details = messages
                describe(displayedCommit)
                if let infoContent, let infoDrop {
                    infoContent.update(infoText())
                    infoDrop.show(under: caption.bounds, of: caption, above: true)
                }
            }
        }
        patchQueue.async { [weak self, root, commits] in
            var changes = [Git.Change]()
            for commit in commits {
                guard self != nil else { return }
                guard let entries = Git.changes(commit, root: root, includePatches: commits.count == 1) else {
                    DispatchQueue.main.async { [weak self] in self?.empty(String(localized: .gitChangesFailed)) }
                    return
                }
                changes += entries
            }
            let snapshot = CommitTree(root: root, changes: Git.grouped(changes, root: root))
            DispatchQueue.main.async { [weak self] in self?.install(snapshot) }
        }
    }

    private func install(_ snapshot: CommitTree) {
        guard !snapshot.files.isEmpty else {
            describe(commits[0])
            empty(String(localized: .gitNoFiles))
            return
        }
        files = snapshot.files
        back.isEnabled = files.count > 1
        next.isEnabled = files.count > 1
        // Keep the arrows in place across digit boundaries, including the wrap back to 1.
        progress.stringValue = "\(files.count)/\(files.count)"
        progress.widthAnchor.constraint(equalToConstant: ceil(progress.intrinsicContentSize.width)).isActive = true
        if commits.count > 1 {
            let ids = Set(files.flatMap { $0.parts.map { $0.commit.id } })
            navigable = commits.filter { ids.contains($0.id) }
        }
        status = snapshot.status
        fileRoot.install(snapshot.scan)
        func index(_ node: FileNode) {
            node.path = node.url.path   // A symlink in the current checkout may point elsewhere.
            if let children = node.children { children.forEach(index) }
            else {
                positions[ObjectIdentifier(node)] = nodes.count
                nodes.append(node)
            }
        }
        index(fileRoot)
        tree?.reloadReview()
        select(0, reveal: body.window != nil)
    }

    private func empty(_ message: String) {
        ticket += 1
        diff.showPatch(CommitDiff(note: message))
    }

    @objc private func finish() { onDone?() }
    @objc private func previous() { select(selected == 0 ? files.count - 1 : selected - 1) }
    @objc private func forward() { select(selected + 1 == files.count ? 0 : selected + 1) }

    func open(_ node: FileNode, focus: Bool, pin: Bool = false) {
        guard let row = positions[ObjectIdentifier(node)] else { return }
        select(row, pin: pin)
        if focus { body.window?.makeFirstResponder(focusedView) }
    }

    func change(for node: FileNode) -> Git.ReviewFile? {
        positions[ObjectIdentifier(node)].map { files[$0] }
    }

    private func totals(_ a: Int?, _ d: Int?) -> NSAttributedString {
        guard let a, let d else { return NSAttributedString(string: String(localized: .gitBinary)) }
        let text = NSMutableAttributedString()
        for (string, color) in [("+\(a)", GitColors.added), ("  −\(d)", GitColors.deleted)] {
            text.append(NSAttributedString(string: string, attributes: [.foregroundColor: color, .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)]))
        }
        return text
    }

    private func select(_ row: Int, pin: Bool = false, reveal: Bool = true) {
        guard files.indices.contains(row) else { return }
        if !openRows.contains(row) {
            if let preview, let i = openRows.firstIndex(of: preview) {
                openRows[i] = row
                places[preview] = nil
            } else { openRows.append(row) }
            preview = row
        }
        if pin, preview == row { preview = nil }
        let changed = selected != row
        if changed, loaded, openRows.contains(selected) { places[selected] = split?.place ?? diff.place }
        selected = row
        if reveal {
            tree?.selectReviewFile(nodes[row])
            onSelect?()
        } else { onTabsChanged?() }
        guard changed else { return }
        Trace.mark("patch select \(row)")
        loaded = false
        clearSplit()
        clearImage()
        let file = files[row]
        describe(file.commit)
        path.stringValue = (file.previous.map { $0 + " → " } ?? "") + file.path
        path.toolTip = path.stringValue
        if file.parts.count == 1 { stats.attributedStringValue = totals(file.last.added, file.last.deleted) }
        else { stats.stringValue = file.first.binary || file.last.binary ? String(localized: .gitBinary) : "" }
        progress.stringValue = "\(row + 1)/\(files.count)"
        progress.setAccessibilityLabel(String(localized: .gitFilePosition(row + 1, files.count)))
        ticket += 1
        let current = ticket
        pendingPatch?.cancel()
        showLoadingIfSlow()
        let density = Double(body.window?.backingScaleFactor ?? Boot.scale)
        let request = Git.Request()
        pendingPatch = request
        patchQueue.async { [weak self, root, sideBySide] in
            guard self != nil, !request.isCancelled else { return }
            Trace.mark("patch start \(row)")
            let pair = ImageComparison.read(file, root: root, density: density)
            guard !request.isCancelled else { return }
            let patch = Git.patch(file, root: root, request: request)
            guard !request.isCancelled else { return }
            Trace.mark("patch ready \(row)")
            let panes = sideBySide && pair == nil && !patch.rows.isEmpty ? CommitDiff.Split(patch) : nil
            var added = 0, deleted = 0
            if file.parts.count > 1 {
                for row in patch.rows {
                    if row.kind == 43 { added += 1 }
                    if row.kind == 45 { deleted += 1 }
                }
            }
            DispatchQueue.main.async { [weak self, added, deleted] in
                guard let self, ticket == current else { return }
                if file.parts.count > 1, !patch.rows.isEmpty { stats.attributedStringValue = totals(added, deleted) }
                diff.showPatch(patch)
                if let p = places[row] { diff.restore(line: p.line, column: p.column, top: p.top) }
                if let pair { installImage(pair, source: !file.first.binary && !file.last.binary) }
                loaded = true
                if let panes, canSplit { installSplit(panes) }
                pendingPatch = nil
                Trace.mark("patch shown \(row)")
            }
        }
    }

    private func textMenu() -> NSMenu? {
        guard canSplit else { return nil }
        let menu = NSMenu()
        for c in [Command.copy, .selectAll, .find] {
            menu.addItem(withTitle: c.title, action: c.selector, keyEquivalent: "")
        }
        menu.addItem(.separator())
        let command = Command.toggleSideBySide
        let item = menu.addItem(withTitle: command.title, action: command.selector, keyEquivalent: "")
        item.state = sideBySide ? .on : .off
        return menu
    }

    func toggleSideBySide() {
        guard canSplit else { return }
        sideBySide.toggle()
        if ProcessInfo.processInfo.environment["MODEST_DUMP"] == nil { Settings.sideBySide = sideBySide }
        if sideBySide { prepareSplit() } else { clearSplit() }
    }

    private func prepareSplit() {
        guard let patch = diff.patch, canSplit, sideBySide, split == nil else { return }
        let current = ticket
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let panes = CommitDiff.Split(patch)
            DispatchQueue.main.async { [weak self] in
                guard let self, ticket == current, canSplit, sideBySide, split == nil else { return }
                installSplit(panes)
            }
        }
    }

    private func installSplit(_ panes: CommitDiff.Split) {
        let focused = body.window?.firstResponder === diff
        let view = SplitDiff(panes, original: diff)
        split = view
        view.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: diff.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: diff.trailingAnchor),
            view.topAnchor.constraint(equalTo: diff.topAnchor),
            view.bottomAnchor.constraint(equalTo: diff.bottomAnchor)
        ])
        if focused { body.window?.makeFirstResponder(view.active) }
        diff.isHidden = true
    }

    private func clearSplit() {
        guard let split else { return }
        let responder = body.window?.firstResponder
        diff.isHidden = false
        if responder === split.left || responder === split.right { body.window?.makeFirstResponder(diff) }
        split.detach()
        self.split = nil
    }

    private func clearImage() {
        guard let bar = imageBar else { return }
        diff.isHidden = false
        if body.window?.firstResponder === bar.canvas { body.window?.makeFirstResponder(diff) }
        bar.canvas.removeFromSuperview()
        bar.removeFromSuperview()
        imageBar = nil
        diffTop.isActive = true
        onImageChange?()
    }

    private func installImage(_ pair: ImageComparison, source: Bool) {
        let bar = ImageReviewBar(pair, source: source, initial: imageMode)
        imageBar = bar
        textStats = stats.attributedStringValue
        let canvas = bar.canvas
        if pair.paired || source {
            bar.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(bar)
            diffTop.isActive = false
            NSLayoutConstraint.activate([
                bar.topAnchor.constraint(equalTo: body.topAnchor),
                bar.leadingAnchor.constraint(equalTo: body.leadingAnchor),
                bar.trailingAnchor.constraint(equalTo: body.trailingAnchor),
                bar.bottomAnchor.constraint(equalTo: diff.topAnchor)
            ])
        }
        canvas.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(canvas)
        NSLayoutConstraint.activate([
            canvas.topAnchor.constraint(equalTo: diff.topAnchor),
            canvas.bottomAnchor.constraint(equalTo: diff.bottomAnchor),
            canvas.leadingAnchor.constraint(equalTo: diff.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: diff.trailingAnchor)
        ])
        canvas.onCancel = { [weak self] in self?.finish() }
        canvas.onChange = { [weak self] in
            self?.updateImageStats()
            self?.onImageChange?()
        }
        bar.onChange = { [weak self] in self?.updateImage() }
        updateImage()
    }

    private func updateImageStats() {
        guard let bar = imageBar else { return }
        if bar.showingSource { stats.attributedStringValue = textStats }
        else { stats.stringValue = bar.status + " · " + bar.canvas.zoomStatus }
    }

    private func updateImage() {
        guard let bar = imageBar else { return }
        if bar.canvas.comparison?.paired == true { imageMode = bar.canvas.mode }
        let switching = bar.canvas.isHidden != bar.showingSource || (!bar.showingSource && !diff.isHidden)
        updateImageStats()
        guard switching else { return }
        if !bar.showingSource { clearSplit() }
        let responder = body.window?.firstResponder
        diff.isHidden = !bar.showingSource
        bar.canvas.isHidden = bar.showingSource
        if bar.showingSource { prepareSplit() }
        onImageChange?()
        if responder === diff || responder === bar.canvas || responder == nil {
            body.window?.makeFirstResponder(focusedView)
        }
    }

    var summary: [String] {
        let commit = displayedCommit
        return [commit.short + "   ·   " + commit.date + " | " + path.stringValue + " | " + progress.stringValue]
            + files.map { $0.reference + " " + $0.kind + " " + $0.path }
            + diff.buffer.lines.prefix(20).map { String(decoding: $0, as: UTF16.self) }
    }
    func debug(_ step: String) {
        if let n = Int(step) { select(n - 1) }
        if step.hasPrefix("image:") { imageBar?.debug(String(step.dropFirst(6))) }
        if step == "split" || step == "splitLeft" || step == "splitView" {
            let action = Command.toggleSideBySide.selector
            let menu: NSMenu?
            if step == "splitView" {
                menu = NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.items.contains { $0.action == action } }
            } else {
                let view = step == "splitLeft" ? split?.left ?? diff : split?.right ?? diff
                guard let window = view.window, let event = NSEvent.mouseEvent(with: .rightMouseDown,
                    location: view.convert(NSPoint(x: 50, y: 8), to: nil), modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
                menu = view.menu(for: event)
            }
            if let menu, let index = menu.items.firstIndex(where: { $0.action == action }) {
                menu.update()
                if menu.items[index].isEnabled { menu.performActionForItem(at: index) }
            }
        }
        if step.hasPrefix("scroll:"), let line = Int(step.dropFirst(7)) { (split?.left ?? diff).debugScroll(toLine: line) }
        if step == "done" { finish() }
        if step == "next" { next.performClick(nil) }
        if step == "prev" { back.performClick(nil) }
        if step == "info" || step == "caption", let window = footer.window {
            let target: NSView = step == "info" ? infoButton : caption
            let point = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
        }
        if step == "older" { older.performClick(nil) }
        if step == "newer" { newer.performClick(nil) }
    }
}
