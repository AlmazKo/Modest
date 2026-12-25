import AppKit
import UniformTypeIdentifiers

/// The sidebar material should never change the contrast of Git controls.
final class GitIsland: NSView {
    static let rowHeight: CGFloat = 28, inset: CGFloat = 8

    override var allowsVibrancy: Bool { false }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = Self.rowHeight / 2
        layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(1).cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.borderWidth = 1 / (window?.backingScaleFactor ?? 2)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// The sidebar: the open folder as a tree. A click (or Return) on a file asks `onOpen` to show it.
final class FileTreeController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate, NSMenuDelegate {
    /// A file or folder got another name (old, new): the open document may be it, or in it.
    var onRename: ((URL, URL) -> Void)?
    /// "Open as Root" on a folder: the tree is to show that folder instead.
    var onRoot: ((URL) -> Void)?
    /// A file or folder went to the Trash.
    var hasDirtyDocument: ((URL) -> Bool)?
    var onDelete: ((URL) -> Void)?
    /// The arrow keys moved the selection onto a file: show it, leaving the keyboard with the tree.
    var onBrowse: ((URL) -> Bool)?
    private var selecting = false   // the selection is being set from code, not by the user
    private var renaming: FileNode?
    /// Returns false when the file was not opened (the user kept unsaved changes, or it is not text).
    var onOpen: ((URL) -> Bool)?
    /// A double click on a file: it gets a tab of its own, which the next file looked at does not take over.
    var onPin: ((URL) -> Bool)?
    private var workingRoot: FileNode?
    var root: FileNode? { review?.fileRoot ?? workingRoot }
    private var current: URL?
    /// Git: a changed file gets its letter (M, A, ?, R) and its colour, a folder holding changes a dot.
    private var status: Git.Status? { review?.status ?? workingStatus }
    var workingStatus: Git.Status? {
        didSet {
            guard isViewLoaded else { return }
            changesButton.isEnabled = workingStatus != nil
            if workingStatus == nil, changedOnly { changedOnly = false; changesButton.on = false; expandedBefore = [] }
            guard review == nil else { return }
            if listsIgnored && !changedOnly { restyle() } else { refresh() }   // what is ignored or changed may be other files now, and with it the rows
        }
    }
    /// The ± in the footer: the tree lists only the files git calls changed, and the folders on the way to them.
    private var changedOnly = false
    private var expandedBefore = [String]()   // the folders that were open when it was switched on: open again when it goes off

    private let outline = TreeOutlineView()
    /// Over the rows: the path of the folder the tree shows, which is not a row itself.
    private let parentPath = NSTextField(labelWithString: "")
    private let heading = NSTextField(labelWithString: "")
    private let upButton = RoundButton(symbol: "arrow.up", label: String(localized: .treeEnclosingFolder))
    private let backButton = RoundButton(symbol: "arrow.uturn.backward", label: String(localized: .treeBack))
    /// The folder the ↑ left, while nothing was done since: a button beside the ↑ leads back to it.
    var backTarget: URL? {
        didSet {
            backButton.isHidden = backTarget == nil
            backButton.toolTip = backTarget.map { String(localized: .treeBackTo($0.lastPathComponent)) }
        }
    }
    /// The ↑ and the way back: a click on them is a step along the same way, not something done in the folder.
    /// Debug: which of the sidebar buttons can do nothing here.
    var dimmedButtons: String { [(upButton, "up"), (changesButton, "changes")].filter { !$0.0.isEnabled }.map(\.1).joined(separator: " ") }
    func isStep(_ view: NSView?) -> Bool { view === upButton || view === backButton }
    private let changesButton = RoundButton(symbol: "plusminus", label: String(localized: .treeChangedFiles), flat: true, weight: .regular, showsHover: false)
    private let emptyNote = NSTextField(labelWithString: String(localized: .treeNoChanges))
    private let searchButton = RoundButton(symbol: "magnifyingglass", label: String(localized: .treeSearchInFolder))
    private let fade = CAGradientLayer()
    private let island = GitIsland()
    private let gitBar = NSView()
    private let branchIcon = NSImageView()
    private let branchLabel = NSButton()
    private let historyButton = RoundButton(symbol: "clock.arrow.circlepath", label: String(localized: .gitHistory), flat: true, weight: .regular, showsHover: false)
    private let tools = NSStackView(), gitTools = NSStackView()
    private var islandHeight: NSLayoutConstraint!
    private let scroll = NSScrollView()
    var onHistory: (() -> Void)?
    @objc func showHistory() { onHistory?() }
    func pressHistory() {
        if let review { review.reference.performClick(nil) }
        else { historyButton.performClick(nil) }
    }

    // Keep the outline, its cells, keyboard handling and settings. Only the source of the rows changes.
    private var review: CommitReview?
    private var beforeReview: (expanded: [FileNode], selection: FileNode?, origin: NSPoint, document: URL?)?

    func showReview(_ mode: CommitReview?) {
        endSearch()
        selecting = true
        defer { selecting = false }
        if review == nil, mode != nil {
            let folders = (0..<outline.numberOfRows).compactMap { row -> FileNode? in
                guard let node = outline.item(atRow: row) as? FileNode, outline.isItemExpanded(node) else { return nil }
                return node
            }
            beforeReview = (folders, outline.item(atRow: outline.selectedRow) as? FileNode, scroll.contentView.bounds.origin, current)
        }
        outline.deselectAll(nil)
        outline.collapseItem(nil, collapseChildren: true)
        review?.closeInfo()
        review?.footer.removeFromSuperview()
        review = mode
        islandHeight.isActive = mode == nil
        if let mode {
            let footer = mode.footer
            island.addSubview(footer)
            NSLayoutConstraint.activate([
                footer.topAnchor.constraint(equalTo: island.topAnchor),
                footer.leadingAnchor.constraint(equalTo: island.leadingAnchor),
                footer.trailingAnchor.constraint(equalTo: island.trailingAnchor),
                footer.bottomAnchor.constraint(equalTo: island.bottomAnchor)
            ])
        }
        updateReference()
        lists.removeAll()
        outline.reloadData()
        if mode == nil, let saved = beforeReview {
            beforeReview = nil
            for node in saved.expanded { outline.expandItem(node) }
            if current == saved.document, let node = saved.selection {
                let row = outline.row(forItem: node)
                if row >= 0 { quietlySelect(row) }
            }
            scroll.contentView.scroll(to: saved.origin)
            scroll.reflectScrolledClipView(scroll.contentView)
            refresh()
            if current != saved.document { select(current) }
        }
        restyle()
    }

    func reloadReview() {
        lists.removeAll()
        outline.reloadData()
        expandAll(in: nil)
        restyle()
    }

    func deselectReviewFile() {
        guard review != nil else { return }
        outline.deselectAll(nil)
    }

    func selectReviewFile(_ file: FileNode) {
        guard let review else { return }
        if outline.row(forItem: file) < 0 {
            var parent = review.fileRoot
            while let child = listed(parent).first(where: { $0.isDirectory && file.path.hasPrefix($0.path + "/") }) {
                outline.expandItem(child)
                parent = child
            }
        }
        let row = outline.row(forItem: file)
        if row >= 0, outline.selectedRow != row { quietlySelect(row) }
    }

    var branch: String? { didSet { if branch != oldValue { updateReference() } } }
    var referenceText: String { review?.reference.title ?? branchLabel.title }

    private func updateReference() {
        guard isViewLoaded else { return }
        gitBar.isHidden = branch == nil || review != nil
        island.isHidden = branch == nil && review == nil
        view.needsLayout = true
        let title = NSMutableAttributedString(string: branch ?? "", attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.labelColor
        ])
        if let slash = title.string.firstIndex(of: "/") {
            title.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor,
                               range: NSRange(title.string.startIndex...slash, in: title.string))
        }
        branchLabel.attributedTitle = title
        branchLabel.toolTip = branch
    }

    @objc private func showBranchMenu() {
        guard let branch, review == nil else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(withTitle: branch, action: nil, keyEquivalent: "").isEnabled = false
        menu.addItem(.separator())
        for (name, selected) in [(String(localized: .gitAllFiles), !changedOnly), (String(localized: .treeChangedFiles), changedOnly)] {
            let item = menu.addItem(withTitle: name, action: #selector(toggleChangedOnly(_:)), keyEquivalent: "")
            item.target = self
            item.state = selected ? .on : .off
            item.isEnabled = !selected && changesButton.isEnabled
        }
        menu.addItem(withTitle: String(localized: .gitHistoryMenu), action: #selector(showHistory), keyEquivalent: "").target = self
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: gitBar.bounds.height + menu.size.height), in: gitBar)
    }

    private let headingDot = NSView()   // the heading is a folder like those under it: paler when ignored, a dot for changes inside
    private var afterHeading: NSLayoutConstraint!
    var headingText: String { parentPath.stringValue + heading.stringValue }

    /// A right click on the folder's name (or anywhere in its row) offers to keep it as a scope, or to stop:
    /// no mark of its own in the row, the Scopes button over the sidebar is what shows there are any.
    let headMenu: NSMenu = {
        let menu = NSMenu()
        menu.addItem(withTitle: String(localized: .menuAddToScopes), action: #selector(AppDelegate.toggleScope(_:)), keyEquivalent: "")   // titled as it opens
        return menu
    }()

    override func viewDidLayout() {
        super.viewDidLayout()
        let bottom = island.isHidden ? 0 : island.frame.height + 2 * GitIsland.inset
        if scroll.contentInsets.bottom == bottom && (island.isHidden || fade.frame == scroll.bounds) { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = scroll.bounds
        fade.startPoint = CGPoint(x: 0.5, y: scroll.isFlipped ? 1 : 0)
        fade.endPoint = CGPoint(x: 0.5, y: scroll.isFlipped ? 0 : 1)
        let h = min(1, Double(bottom / max(1, scroll.bounds.height)))
        fade.locations = [0, NSNumber(value: h * 0.2), NSNumber(value: h * 0.82), NSNumber(value: h)]
        scroll.layer?.mask = island.isHidden ? nil : fade
        CATransaction.commit()
        if scroll.contentInsets.bottom != bottom {
            scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: bottom, right: 0)
        }
    }

    override func loadView() {
        outline.configure(column: "name", style: .sourceList)
        updateMetrics()
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(clicked)
        outline.doubleAction = #selector(doubleClicked)
        outline.onReturn = { [weak self] in self?.activate(row: self?.outline.selectedRow ?? -1) }
        outline.onCommandReturn = { [weak self] in self?.rootChosen() }
        outline.onKey = { [weak self] in self?.speedSearch($0) ?? false }
        outline.onLeave = { [weak self] in if self?.browsing == false { self?.endSearch() } }
        outline.allowsTypeSelect = false   // typing is the speed search's
        let menu = NSMenu()
        menu.delegate = self
        let asRoot = menu.addItem(withTitle: String(localized: .treeOpenAsRoot), action: #selector(openAsRoot), keyEquivalent: "\r")
        asRoot.keyEquivalentModifierMask = .command   // (shown beside it; the key itself is the tree's, see onCommandReturn)
        asRoot.target = self
        asRoot.tag = 1   // folders only
        // On a folder they open and close everything in it; off the rows, the whole tree.
        for (title, action) in [(String(localized: .commandFoldExpandAll), #selector(expandFromMenu)), (String(localized: .commandFoldCollapseAll), #selector(collapseFromMenu))] {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.tag = 2   // folders, and the empty space under the rows
        }
        let rule = NSMenuItem.separator()
        rule.tag = 1
        menu.addItem(rule)
        menu.addItem(withTitle: String(localized: .treeRename), action: #selector(rename), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: .treeCopyPath), action: #selector(copyPath), keyEquivalent: "").target = self
        menu.addItem(withTitle: String(localized: .treeCopyRelativePath), action: #selector(copyRelativePath), keyEquivalent: "").target = self
        menu.addItem(withTitle: String(localized: .commandRevealInFinder), action: #selector(reveal), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: .treeTrashMenu), action: #selector(trash), keyEquivalent: "").target = self
        outline.menu = menu
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: Settings.changed, object: nil)
        scroll.wantsLayer = true
        fade.colors = [0.0, 0.0, 0.85, 1.0].map { NSColor.black.withAlphaComponent($0).cgColor }
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay      // over the rows, not a strip of its own beside them
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false   // it begins under the heading, not under the toolbar
        parentPath.font = .systemFont(ofSize: 13)
        parentPath.lineBreakMode = .byTruncatingHead
        parentPath.setContentCompressionResistancePriority(.init(248), for: .horizontal)
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        heading.lineBreakMode = .byTruncatingMiddle
        heading.setContentCompressionResistancePriority(.init(249), for: .horizontal)
        for label in [parentPath, heading] {
            label.maximumNumberOfLines = 1
            label.cell?.usesSingleLineMode = true
        }
        let up = upButton
        up.toolTip = String(localized: .treeShowTheEnclosingFolder)
        up.action = #selector(AppDelegate.showEnclosingFolder(_:))   // (no target: the application's delegate answers)
        let search = searchButton
        search.toolTip = String(localized: .treeSearchHelp)
        search.action = #selector(AppDelegate.searchInFolder(_:))
        let changes = changesButton
        changes.toolTip = String(localized: .treeChangedFilesHelp)
        changes.target = self
        changes.action = #selector(toggleChangedOnly(_:))
        changes.isEnabled = status != nil
        backButton.action = #selector(AppDelegate.showFolderBack(_:))
        backButton.isHidden = backTarget == nil
        historyButton.toolTip = String(localized: .gitHistory)
        historyButton.target = self
        historyButton.action = #selector(showHistory)
        gitTools.addArrangedSubview(historyButton)
        gitTools.addArrangedSubview(changes)
        gitTools.spacing = 1
        gitTools.setHuggingPriority(.required, for: .horizontal)
        for button in [backButton, up, search] { tools.addArrangedSubview(button) }
        tools.spacing = 3
        emptyNote.font = .systemFont(ofSize: 12)
        emptyNote.textColor = .tertiaryLabelColor
        emptyNote.isHidden = true
        let box = NSView(), head = NSView()
        headingDot.wantsLayer = true
        headingDot.layer?.cornerRadius = 3
        headingDot.isHidden = true
        head.menu = headMenu
        let headerRule = NSBox()
        headerRule.boxType = .custom
        headerRule.borderWidth = 0
        headerRule.fillColor = .separatorColor
        afterHeading = heading.trailingAnchor.constraint(lessThanOrEqualTo: tools.leadingAnchor, constant: -7)
        let icon = NSImage(size: NSSize(width: 12, height: 14), flipped: true) { _ in
            let path = NSBezierPath()
            path.lineWidth = 1.3
            path.appendOval(in: NSRect(x: 0.75, y: 0.75, width: 4, height: 4))
            path.appendOval(in: NSRect(x: 6.75, y: 2.75, width: 4, height: 4))
            path.move(to: NSPoint(x: 2.75, y: 4.75))
            path.line(to: NSPoint(x: 2.75, y: 13))
            path.move(to: NSPoint(x: 2.75, y: 9.75))
            path.line(to: NSPoint(x: 6.75, y: 9.75))
            path.curve(to: NSPoint(x: 8.75, y: 7.75), controlPoint1: NSPoint(x: 7.85, y: 9.75), controlPoint2: NSPoint(x: 8.75, y: 8.85))
            path.line(to: NSPoint(x: 8.75, y: 6.75))
            path.lineCapStyle = .round
            NSColor.black.setStroke()
            path.stroke()
            return true
        }
        icon.isTemplate = true
        branchIcon.image = icon
        branchIcon.contentTintColor = .controlAccentColor
        branchIcon.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(showBranchMenu)))
        branchLabel.setAccessibilityLabel(String(localized: .fileBranch))
        branchLabel.isBordered = false
        branchLabel.bezelStyle = .regularSquare
        branchLabel.cell?.lineBreakMode = .byTruncatingMiddle
        branchLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        branchLabel.target = self
        branchLabel.action = #selector(showBranchMenu)
        island.wantsLayer = true
        islandHeight = island.heightAnchor.constraint(equalToConstant: GitIsland.rowHeight)
        gitBar.translatesAutoresizingMaskIntoConstraints = false
        island.addSubview(gitBar)
        for v in [branchIcon, branchLabel, gitTools] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            gitBar.addSubview(v)
        }
        for v in [parentPath, heading, headingDot, tools, headerRule] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            head.addSubview(v)
        }
        for v in [head, scroll, emptyNote, island] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(v)
        }
        NSLayoutConstraint.activate([
            head.topAnchor.constraint(equalTo: box.safeAreaLayoutGuide.topAnchor),
            head.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            head.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            head.heightAnchor.constraint(equalToConstant: 32),
            tools.centerYAnchor.constraint(equalTo: head.centerYAnchor),
            tools.trailingAnchor.constraint(equalTo: head.trailingAnchor, constant: -12),
            heading.centerYAnchor.constraint(equalTo: tools.centerYAnchor),
            island.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: GitIsland.inset),
            island.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -GitIsland.inset),
            island.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -GitIsland.inset),
            islandHeight,
            gitBar.leadingAnchor.constraint(equalTo: island.leadingAnchor),
            gitBar.trailingAnchor.constraint(equalTo: island.trailingAnchor),
            gitBar.bottomAnchor.constraint(equalTo: island.bottomAnchor),
            gitBar.heightAnchor.constraint(equalToConstant: GitIsland.rowHeight),
            gitTools.trailingAnchor.constraint(equalTo: gitBar.trailingAnchor, constant: -6),
            gitTools.centerYAnchor.constraint(equalTo: gitBar.centerYAnchor),
            parentPath.widthAnchor.constraint(greaterThanOrEqualToConstant: 0),
            parentPath.leadingAnchor.constraint(equalTo: head.leadingAnchor, constant: 14),
            parentPath.firstBaselineAnchor.constraint(equalTo: heading.firstBaselineAnchor),
            heading.leadingAnchor.constraint(equalTo: parentPath.trailingAnchor),
            afterHeading,
            branchIcon.leadingAnchor.constraint(equalTo: gitBar.leadingAnchor, constant: 10),
            branchIcon.centerYAnchor.constraint(equalTo: branchLabel.centerYAnchor),
            branchLabel.leadingAnchor.constraint(equalTo: branchIcon.trailingAnchor, constant: 4),
            branchLabel.trailingAnchor.constraint(lessThanOrEqualTo: gitTools.leadingAnchor, constant: -7),
            branchLabel.centerYAnchor.constraint(equalTo: gitBar.centerYAnchor),
            headerRule.leadingAnchor.constraint(equalTo: head.leadingAnchor, constant: 10),
            headerRule.trailingAnchor.constraint(equalTo: head.trailingAnchor, constant: -10),
            headerRule.bottomAnchor.constraint(equalTo: head.bottomAnchor),
            headerRule.heightAnchor.constraint(equalToConstant: 0.5),
            headingDot.centerXAnchor.constraint(equalTo: tools.leadingAnchor, constant: -10),
            headingDot.centerYAnchor.constraint(equalTo: heading.centerYAnchor),
            headingDot.widthAnchor.constraint(equalToConstant: 6),
            headingDot.heightAnchor.constraint(equalToConstant: 6),
            scroll.topAnchor.constraint(equalTo: head.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            emptyNote.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            emptyNote.topAnchor.constraint(equalTo: head.bottomAnchor, constant: 28),
        ])
        // The speed search's query, over the folder's name: in the middle, kept inside the sidebar.
        searchPopup.isHidden = true
        searchPopup.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(searchPopup)
        let middle = searchPopup.centerXAnchor.constraint(equalTo: head.centerXAnchor)
        middle.priority = .defaultHigh
        NSLayoutConstraint.activate([
            middle,
            searchPopup.centerYAnchor.constraint(equalTo: head.centerYAnchor),
            searchPopup.leadingAnchor.constraint(greaterThanOrEqualTo: head.leadingAnchor, constant: 12),
            searchPopup.trailingAnchor.constraint(lessThanOrEqualTo: head.trailingAnchor, constant: -12),
        ])
        view = box
        updateReference()
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: NSApplication.didBecomeActiveNotification, object: nil)
    }

    /// The "…" over the sidebar: what stands beside a file's name.
    static func optionsMenu() -> NSMenu {
        let menu = NSMenu()
        for (title, value) in [(String(localized: .treeFileSize), "size"), (String(localized: .treeDateModified), "date"), (String(localized: .treeNothing), "none")] {
            let item = menu.addItem(withTitle: title, action: #selector(AppDelegate.showTreeDetail(_:)), keyEquivalent: "")
            item.representedObject = value
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: .treeGitStatusMarks), action: #selector(AppDelegate.toggleTreeGitMarks(_:)), keyEquivalent: "")
        menu.addItem(withTitle: String(localized: .treeHiddenFiles), action: #selector(AppDelegate.toggleTreeHiddenFiles(_:)), keyEquivalent: "")
        menu.addItem(withTitle: String(localized: .treeIgnoredFiles), action: #selector(AppDelegate.toggleTreeIgnoredFiles(_:)), keyEquivalent: "")
        menu.addItem(withTitle: String(localized: .treeCompactFolders), action: #selector(AppDelegate.toggleTreeCompactFolders(_:)), keyEquivalent: "")
        return menu
    }

    func show(_ folder: URL, revealing file: URL?) {
        _ = view
        endSearch()
        reading.removeAll()
        lists.removeAll()
        expandedBefore = []
        let next = FileNode(url: folder, isDirectory: true)
        shallowRoot = Self.isHomeOrAncestor(next.path) || root?.path.hasPrefix(next.path + "/") == true
        workingRoot = next
        // Drop the previous root's status and filter before the first scan, even in the same repository.
        workingStatus = nil
        upButton.isEnabled = next.url.path != "/"   // the top: nothing encloses it
        revealPath = shallowRoot ? file?.resolvingSymlinksInPath().path : nil
        next.filter.showHidden = listsHidden
        // Compress the parent path first so the folder name survives a narrow sidebar.
        let path = (folder.path as NSString).abbreviatingWithTildeInPath
        let name = (path as NSString).lastPathComponent
        parentPath.stringValue = String(path.dropLast(name.count))
        heading.stringValue = name
        parentPath.toolTip = folder.path
        heading.toolTip = folder.path
        view.needsLayout = true
        outline.reloadData()
        restyle()
        select(file)
    }

    /// Files change behind the app's back; coming back to it is when that shows.
    /// The tree stays as the reader left it: what was selected, what was open, where it was scrolled to.
    /// It is not brought back to the file in the editor — a build rewriting files would do that every
    /// few seconds, under the hand of someone looking through another part of a big tree.
    ///
    /// Only the folders whose entries changed are reloaded, and with none changed the rows are just filled in
    /// again (sizes, a rename given up). Reloading everything on each call cost more than time: AppKit never
    /// frees the disclosure button of a row it reloads, and a build under the open folder calls this every
    /// third of a second — thousands of buttons, a hundred megabytes, after an afternoon.
    @objc func refresh() {
        guard review == nil, let root else { return }
        root.filter.leftOut = listsIgnored ? nil : status
        root.filter.showHidden = listsHidden
        root.filter.only = changedOnly ? status : nil
        var changed = [FileNode]()
        root.refresh(&changed)
        guard !changed.isEmpty else { restyle(); return }
        lists.removeAll()
        if compact {
            // A folder that changed may have joined a row or left one: it is the folder that row is in that lists anew.
            changed = changed.map { folder -> FileNode in
                var node = root, above = root
                for part in folder.url.path.dropFirst(root.url.path.count).split(separator: "/") {
                    guard let next = node.loaded.first(where: { $0.name == part }) else { break }
                    if node === root || outline.row(forItem: node) >= 0 { above = node }
                    node = next
                }
                return above
            }
        }
        let chosen = outline.item(atRow: outline.selectedRow) as? FileNode
        let clip = outline.enclosingScrollView?.contentView
        let origin = clip?.bounds.origin
        selecting = true
        if changed.contains(where: { $0 === root }) { outline.reloadData() } else { for folder in changed { outline.reloadItem(folder, reloadChildren: true) } }
        let row = chosen.map { outline.row(forItem: $0) } ?? -1
        if row >= 0 { outline.selectRowIndexes([row], byExtendingSelection: false) } else { outline.deselectAll(nil) }
        selecting = false
        if let clip, let origin, clip.bounds.origin != origin {
            clip.scroll(to: origin)
            outline.enclosingScrollView?.reflectScrolledClipView(clip)
        }
        restyle()
    }

    /// Narrows the tree to what changed, every folder of it open: the changes are what is looked for. Switched off,
    /// the tree is as it was before — the same folders open.
    @objc private func toggleChangedOnly(_ sender: Any?) {
        guard review == nil, let root, status != nil else { return }
        changedOnly.toggle()
        changesButton.on = changedOnly
        if changedOnly {
            expandedBefore = (0..<outline.numberOfRows).compactMap { row in
                (outline.item(atRow: row) as? FileNode).flatMap { outline.isItemExpanded($0) ? $0.url.path : nil }
            }
            refresh()
            expandAll(in: nil)
        } else {
            outline.collapseItem(nil, collapseChildren: true)
            refresh()
            for path in expandedBefore {   // in row order: a folder after the one it is in
                var node = root
                for part in path.dropFirst(root.url.path.count).split(separator: "/") {
                    guard let next = node.loaded.first(where: { $0.name == part }) else { break }
                    node = next
                }
                if node !== root { outline.expandItem(node) }
            }
            expandedBefore = []
        }
        select(current)
    }

    /// Marks the file the editor shows, expanding the folders on the way to it.
    func select(_ url: URL?) {
        // Documents can change behind the review tree. Reveal the new one when review ends.
        current = url
        guard review == nil else { return }
        selecting = true
        defer { selecting = false }
        guard let url, let root, url.path.hasPrefix(root.url.path + "/") else { outline.deselectAll(nil); return }
        var node = root
        for part in url.path.dropFirst(root.url.path.count + 1).split(separator: "/") {
            // A folder on the way that is not read yet is read first; the way is taken up again when it has come.
            guard let children = node.children else { read(node); return }
            guard let next = children.first(where: { $0.name == part }) else { return }
            if node !== root { outline.expandItem(node) }
            node = next
        }
        let row = outline.row(forItem: node)
        if row >= 0 {
            outline.selectRowIndexes([row], byExtendingSelection: false)
            outline.scrollRowToVisible(row)
        }
    }

    /// A click selects. On a file that has already opened it (the selection moved first); a folder is only
    /// selected — it opens and closes on a double click, Return or its arrow, and the editor is left alone.
    @objc private func clicked() {
        guard let node = outline.item(atRow: outline.clickedRow) as? FileNode, !node.isDirectory, review == nil, node.url != current else { return }
        activate(row: outline.clickedRow)
    }

    @objc private func doubleClicked() {
        guard let node = outline.item(atRow: outline.clickedRow) as? FileNode else { return }
        if node.isDirectory { activate(row: outline.clickedRow) }
        else if let review { review.open(node, focus: true, pin: true) }
        else { _ = onPin?(node.url) }
    }

    /// Up and Down walk the tree and the editor follows: each file the selection lands on is shown.
    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !selecting, let node = outline.item(atRow: outline.selectedRow) as? FileNode else { return }
        browse(node)
    }

    private func browse(_ node: FileNode) {
        if let review { review.open(node, focus: false); return }
        guard !node.isDirectory, node.url != current else { return }
        browsing = true   // the keyboard goes to the editor and comes straight back: a search goes on
        defer { browsing = false }
        if onBrowse?(node.url) != true { select(current) }
    }
    private var browsing = false

    func focus() { view.window?.makeFirstResponder(outline) }

    // MARK: Folding

    /// The folder the buttons act on: the selected one, or the one the selected file is in; nil is the whole tree.
    private var chosenFolder: FileNode? {
        guard let node = outline.item(atRow: outline.selectedRow) as? FileNode else { return nil }
        return node.isDirectory ? node : outline.parent(forItem: node) as? FileNode
    }

    /// Folders not worth opening in a sweep: thousands of files nobody reads.
    private static let heavy: Set<String> = ["node_modules", "build", "target", "DerivedData", "Pods", ".gradle", ".venv", "venv", ".build", "dist", "Vendor"]

    /// Opens the folder and every folder in it — but for the heavy ones, and not past a few thousand rows.
    /// nil: every folder of the tree.
    private func expandAll(in folder: FileNode?) {
        let expansionRowLimit = 3000
        var budget = expansionRowLimit
        func open(_ node: FileNode) {
            _ = node.loaded   // read here and now: a folder left to be read behind closes its folders again when it comes
            outline.expandItem(node)
            for child in node.loaded where child.isDirectory && budget > 0 && !FileTreeController.heavy.contains(child.name) {
                budget -= node.loaded.count
                open(child)
            }
        }
        if let folder { open(folder) } else { for node in root?.loaded ?? [] where node.isDirectory && !FileTreeController.heavy.contains(node.name) { open(node) } }
    }

    private func collapseAll(in folder: FileNode?) {
        if let folder {
            outline.collapseItem(folder, collapseChildren: true)
            let row = outline.row(forItem: folder)
            selecting = true
            if row >= 0 { outline.selectRowIndexes([row], byExtendingSelection: false) }   // the file that was selected is out of sight now
            selecting = false
        } else {
            outline.collapseItem(nil, collapseChildren: true)
        }
    }

    private var treeFont = NSFont.systemFont(ofSize: 13)
    private var showsGuides = true

    private func updateMetrics() {
        let size = Settings.treeSize
        treeFont = .systemFont(ofSize: size)
        showsGuides = Settings.treeGuides
        let height = ceil(size * 1.2) + CGFloat(Settings.treeSpacing)
        if outline.rowHeight != height { outline.rowHeight = height }
    }

    private var listsIgnored = Settings.treeIgnoredFiles
    private var listsHidden = Settings.treeHiddenFiles
    @objc private func settingsChanged() {
        updateMetrics()
        if compact != Settings.treeCompactFolders {   // other rows altogether: the outline is asked for all of them again
            compact.toggle()
            lists.removeAll()
            outline.reloadData()
            if let node = review?.current { expandAll(in: nil); selectReviewFile(node) } else { select(current) }
        } else if listsIgnored != Settings.treeIgnoredFiles || listsHidden != Settings.treeHiddenFiles {
            listsIgnored = Settings.treeIgnoredFiles
            listsHidden = Settings.treeHiddenFiles
            refresh()
        } else { restyle() }
    }

    /// Fills in again the rows that have views — those on screen and a few around them, however long the tree.
    @objc private func restyle() {
        upButton.busy = root.map(waits) ?? false   // the whole tree is being read
        emptyNote.isHidden = review != nil || !(changedOnly && root?.children?.isEmpty == true)
        if let root {
            let ignored = status?.isIgnored(root.path) == true
            parentPath.textColor = ignored ? .tertiaryLabelColor : .secondaryLabelColor
            heading.textColor = ignored ? .tertiaryLabelColor : .labelColor
            headingDot.isHidden = !(Settings.treeGitMarks && status?.hasChanges(folder: root.path) == true)
            headingDot.layer?.backgroundColor = GitColors.modified.cgColor
            let after: CGFloat = headingDot.isHidden ? -7 : -18
            if afterHeading.constant != after { afterHeading.constant = after; view.needsLayout = true }
        }
        outline.enumerateAvailableRowViews { [self] view, row in
            guard let node = outline.item(atRow: row) as? FileNode else { return }
            (view as? GuideRowView)?.showsGuides = showsGuides
            if let cell = view.view(atColumn: 0) as? FileCell { configure(cell, for: node) }
        }
    }

    // MARK: Right click

    /// The row the menu was opened on.
    private var menuNode: FileNode? { menuProbe ?? outline.item(atRow: outline.clickedRow) as? FileNode }
    private var menuProbe: FileNode?   // debug: the row a menu is asked about without a click

    func menuNeedsUpdate(_ menu: NSMenu) {
        // Only what can be done with the row is there: a file has nothing to expand or to open as a root.
        for item in menu.items {
            if review != nil, item.tag != 2, item.action != #selector(copyPath), item.action != #selector(copyRelativePath) {
                item.isHidden = true
                continue
            }
            item.isHidden = !(item.tag == 2 ? menuNode?.isDirectory != false : menuNode != nil && (item.tag != 1 || menuNode?.isDirectory == true))
        }
    }

    @objc private func expandFromMenu() { expandAll(in: menuNode) }
    @objc private func collapseFromMenu() { collapseAll(in: menuNode) }

    @objc fileprivate func rootButtonClicked(_ sender: NSButton) {
        guard let node = outline.item(atRow: outline.row(for: sender)) as? FileNode, node.isDirectory else { return }
        onRoot?(node.url)
    }

    /// ⌘↩ in the tree: Open as Root for the chosen folder. A file is no root.
    private func rootChosen() {
        guard review == nil else { return }
        guard let node = outline.item(atRow: outline.selectedRow) as? FileNode, node.isDirectory else { NSSound.beep(); return }
        onRoot?(node.url)
    }

    @objc private func openAsRoot() {
        if let node = menuNode, node.isDirectory { onRoot?(node.url) }
    }

    @objc private func reveal() {
        if let node = menuNode { NSWorkspace.shared.activateFileViewerSelecting([node.url]) }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc private func copyPath() {
        if let node = menuNode { copy(node.url.path) }
    }

    /// From the open folder down: "Sources/main.swift".
    @objc private func copyRelativePath() {
        guard let node = menuNode, let root else { return }
        copy(String(node.url.path.dropFirst(root.url.path.count + 1)))
    }

    /// To the Trash, after asking: it can be put back from there.
    @objc private func trash() {
        guard let node = menuNode else { return }
        var notes = [String]()
        if node.isDirectory { notes.append(String(localized: .treeTrashFolderWarning)) }
        if hasDirtyDocument?(node.url) == true { notes.append(String(localized: .treeTrashOpenWarning)) }
        // By the row it is about; a row that is not on screen (a test names it by its path) — at the top of the tree.
        let row = outline.row(forItem: node)
        let rect = row >= 0 ? outline.rect(ofRow: row).intersection(outline.visibleRect) : NSRect(x: 0, y: outline.visibleRect.minY, width: outline.visibleRect.width, height: 0)
        guard Popup.Question.choose(String(localized: .treeTrashQuestion(node.name)), detail: notes.isEmpty ? nil : notes.joined(separator: " "),
                                    answers: [.init(String(localized: .treeTrashConfirmation), destructive: true)], under: rect, of: outline) == 0 else { return }
        moveToTrash(node)
    }

    /// Turns the row's name into a field to type the new one in; Return renames, Esc leaves it.
    @objc private func rename() {
        guard let node = menuNode, let cell = outline.view(atColumn: 0, row: outline.clickedRow, makeIfNecessary: false) as? FileCell else { return }
        renaming = node
        cell.beginRename(delegate: self, of: node.name)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, let node = renaming else { return }
        renaming = nil
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        (field.superview as? FileCell)?.endRename()
        move(node, toName: name)
    }

    private func move(_ node: FileNode, toName name: String) {
        guard review == nil else { return }
        guard !name.isEmpty, name != node.name, name != ".", name != "..", FileNameFormatter.allows(name) else { refresh(); return }
        let target = node.url.deletingLastPathComponent().appendingPathComponent(name)
        do {
            try FileManager.default.moveItem(at: node.url, to: target)
            moved(node.url, to: target)
            onRename?(node.url, target)
        } catch {
            NSSound.beep()   // taken name, no permission: the old name stays
            refresh()
        }
    }

    /// A file or folder got a new name — here or from its tab: the file on screen keeps its row under it.
    func moved(_ old: URL, to new: URL) {
        guard let current, current.path == old.path || current.path.hasPrefix(old.path + "/") else { refresh(); return }
        refresh()
        select(URL(fileURLWithPath: new.path + current.path.dropFirst(old.path.count)))   // its row is a new one: chosen again
    }

    private func moveToTrash(_ node: FileNode) {
        guard review == nil else { return }
        do {
            try FileManager.default.trashItem(at: node.url, resultingItemURL: nil)
            if let current, current.path == node.url.path || current.path.hasPrefix(node.url.path + "/") { self.current = nil }
            onDelete?(node.url)
        } catch {
            NSSound.beep()
        }
        refresh()
    }

    // MARK: Speed search

    /// Typing in the tree looks for a name among the rows on screen — what the open folders hold, not what is folded
    /// away — as IDEA's speed search does: the parts found are tinted, the selection goes to the first row that has
    /// them, ↑ ↓ go from one such row to the next, Return opens it; Esc, a click or the keyboard leaving ends it.
    /// Going from row to row opens nothing; only a search that leaves one file shows it, as the arrows would.
    private var query = ""
    private var found = [ObjectIdentifier: [NSRange]]()
    private var foundRows = [Int]()
    private let searchPopup = SearchPopup()
    var visibleSearch: String? { searchPopup.isHidden ? nil : query }

    private func speedSearch(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        switch event.keyCode {
        case 53:   // Esc
            if query.isEmpty, let review { review.onDone?(); return true }
            guard !query.isEmpty else { return false }
            endSearch()
        case 51:   // Delete
            guard !query.isEmpty else { return false }
            if query.count == 1 {
                endSearch()
            } else {
                query.removeLast()
                searchChanged()
            }
        case 125, 126:   // ↓ ↑
            guard !query.isEmpty else { return false }
            searchStep(event.keyCode == 125 ? 1 : -1)
        case 36, 76:   // Return
            guard !query.isEmpty else { return false }
            searchOpen()
        default:
            guard let typed = event.characters, typed.count == 1, let scalar = typed.unicodeScalars.first,
                  scalar.value >= 32, scalar.value < 0xF700, !(query.isEmpty && typed == " ") else { return false }
            typeSearch(typed)
        }
        return true
    }

    /// Longer than this a name is not looked for: the keys after it are let go.
    static let queryLimit = 24

    func typeSearch(_ text: String) {
        let longer = String((query + text).prefix(FileTreeController.queryLimit))
        guard longer != query else { return }
        query = longer
        // Esc is caught as it comes in, before AppKit hands it out: in the active window it never reached the tree.
        if escapes == nil {
            escapes = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.keyCode == 53, event.window === self.outline.window,
                      event.modifierFlags.intersection([.command, .control, .option]).isEmpty, !self.query.isEmpty else { return event }
                self.endSearch()
                return nil
            }
        }
        searchChanged()
    }
    private var escapes: Any?

    /// The rows are found again; the selection stays where it is if its row still matches, else goes to the next one that does.
    private func searchChanged(moving: Bool = true) {
        found.removeAll()
        foundRows.removeAll()
        for row in 0..<outline.numberOfRows {
            guard let node = outline.item(atRow: row) as? FileNode, let parts = FileTreeController.match(label(node), query) else { continue }
            found[ObjectIdentifier(node)] = parts
            foundRows.append(row)
        }
        if moving, let row = foundRows.first(where: { $0 >= max(outline.selectedRow, 0) }) ?? foundRows.first { quietlySelect(row) }
        searchPopup.show(query, missed: foundRows.isEmpty)
        restyle()
        // A folder still being read may contain another match.
        if moving, (review != nil || reading.isEmpty), foundRows.count == 1, let node = outline.item(atRow: foundRows[0]) as? FileNode { browse(node) }
    }

    func searchStep(_ by: Int) {
        let at = outline.selectedRow
        if let row = by > 0 ? foundRows.first(where: { $0 > at }) : foundRows.last(where: { $0 < at }) { quietlySelect(row) }
    }

    func searchOpen() {
        let row = outline.selectedRow
        endSearch()
        activate(row: row)
    }

    func endSearch() {
        guard !query.isEmpty else { return }
        if let escapes { NSEvent.removeMonitor(escapes) }
        escapes = nil
        searchPopup.isHidden = true
        query = ""
        found.removeAll()
        foundRows.removeAll()
        restyle()
    }

    private func quietlySelect(_ row: Int) {
        selecting = true
        outline.selectRowIndexes([row], byExtendingSelection: false)
        outline.scrollRowToVisible(row)
        selecting = false
    }

    func outlineViewItemDidExpand(_ notification: Notification) { expansionChanged(notification) }
    func outlineViewItemDidCollapse(_ notification: Notification) { expansionChanged(notification) }

    private func expansionChanged(_ notification: Notification) {
        if !reading.isEmpty, let node = notification.userInfo?["NSObject"] as? FileNode {
            updateProgress(node)
        }
        // AppKit's disclosure button can take a click without sending mouseDown to the outline.
        // Expanding the path to a file from code must leave the editor's focus alone.
        if !selecting, let event = NSApp.currentEvent, event.window === outline.window,
           event.type == .leftMouseDown || event.type == .leftMouseUp {
            let point = outline.convert(event.locationInWindow, from: nil)
            let row = outline.row(at: point)
            if row >= 0, outline.frameOfOutlineCell(atRow: row).contains(point) {
                endSearch()
                focus()
            }
        }
        if !query.isEmpty { searchChanged(moving: false) }
    }

    /// Where `query` is in `name`: as one piece anywhere in it, or failing that letter by letter from the starts of
    /// its words — "ctm" finds CopyTradingModule, "ab-c" ab-config. Case does not matter. Nil when it is not there.
    static func match(_ name: String, _ query: String) -> [NSRange]? {
        let n = name as NSString
        let whole = n.range(of: query, options: [.caseInsensitive, .diacriticInsensitive])
        if whole.location != NSNotFound { return [whole] }
        let chars = Array(name.utf16), wanted = Array(query.lowercased().utf16)
        func lower(_ c: UInt16) -> UInt16 { c >= 65 && c <= 90 ? c + 32 : c }
        func letter(_ c: UInt16) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c > 127 }
        func starts(_ i: Int) -> Bool {
            if i == 0 { return true }
            let c = chars[i], b = chars[i - 1]
            if !letter(b) { return letter(c) || c == wanted.first }
            return (c >= 65 && c <= 90 && !(b >= 65 && b <= 90)) || (c >= 48 && c <= 57 && !(b >= 48 && b <= 57))
        }
        var parts = [NSRange](), q = 0, last = -2
        for i in chars.indices where q < wanted.count {
            guard lower(chars[i]) == wanted[q], i == last + 1 || starts(i) || !letter(wanted[q]) else { continue }
            if i == last + 1, var piece = parts.popLast() { piece.length += 1; parts.append(piece) } else { parts.append(NSRange(location: i, length: 1)) }
            last = i
            q += 1
        }
        return q == wanted.count ? parts : nil
    }

    /// Debug: "down" / "up" press an arrow in the tree, "expand" / "collapse" are the menu's Expand All and Collapse All on the selected folder,
    /// "rename:<path>=<name>" and "trash:<path>" do what the menu does, without the field or the question.
    func debug(_ step: String) {
        func node(_ path: Substring) -> FileNode? {
            var node = root
            for part in path.split(separator: "/") { node = node?.loaded.first { $0.name == part } }
            return node
        }
        switch step {
        case "last": if outline.numberOfRows > 0 { outline.scrollRowToVisible(outline.numberOfRows - 1) }
        case "changed": toggleChangedOnly(nil)
        case "exitreview": review?.exitReviewButton.performClick(nil)
        case "down", "up":
            let row = outline.selectedRow + (step == "down" ? 1 : -1)
            if row >= 0 && row < outline.numberOfRows { outline.selectRowIndexes([row], byExtendingSelection: false) }
        case "click", "doubleclick":   // on the selected row
            let node = outline.item(atRow: outline.selectedRow) as? FileNode
            if review != nil {
                if step == "doubleclick", let node, !node.isDirectory { review?.open(node, focus: true, pin: true) }
                else if step == "doubleclick" { activate(row: outline.selectedRow) }
                else if let node { browse(node) }
            } else if step == "click" { if let node, !node.isDirectory, node.url != current { activate(row: outline.selectedRow) } }
            else if let node { if node.isDirectory { activate(row: outline.selectedRow) } else { _ = onPin?(node.url) } }
        case "rootbutton":
            if outline.selectedRow >= 0, let cell = outline.view(atColumn: 0, row: outline.selectedRow, makeIfNecessary: false) as? FileCell,
               let button = cell.rootButton, !button.isHidden { button.performClick(nil) }
        case "focus": view.window?.makeFirstResponder(outline)   // the keyboard is in the tree, as after a click there
        case "searchnext": searchStep(1)
        case "searchprev": searchStep(-1)
        case "searchopen": searchOpen()
        case "searchend": endSearch()
        case "refresh": refresh()
        case "commandreturn": rootChosen()
        case "expand": expandAll(in: chosenFolder)
        case "collapse": collapseAll(in: chosenFolder)
        default:
            if step.hasPrefix("delayread:") {
                nextReadDelay = Int(step.dropFirst(10)) ?? 0
            } else if step.hasPrefix("search:") {   // "search:ctm" types into the tree's speed search
                typeSearch(String(step.dropFirst(7)))
            } else if let colon = step.firstIndex(of: ":"),
                      let offset = ["disclose": 0, "discloseLeft": -10, "discloseRight": 10][String(step[..<colon])],
                      let n = node(step[step.index(after: colon)...]), let window = outline.window {
                let row = outline.row(forItem: n)
                guard row >= 0 else { return }
                let frame = outline.frameOfOutlineCell(atRow: row)
                let point = outline.convert(NSPoint(x: frame.midX + CGFloat(offset), y: frame.midY), to: nil)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                        NSApp.postEvent(event, atStart: false)
                    }
                }
            } else if step.hasPrefix("rename:"), let eq = step.firstIndex(of: "="), let n = node(step[step.index(step.startIndex, offsetBy: 7)..<eq]) {
                move(n, toName: String(step[step.index(after: eq)...]))
            } else if step.hasPrefix("root:"), let n = node(step.dropFirst(5)), n.isDirectory {
                onRoot?(n.url)
            } else if step.hasPrefix("trash:"), let n = node(step.dropFirst(6)) {
                moveToTrash(n)
            } else if step.hasPrefix("asktrash:"), let n = node(step.dropFirst(9)) {   // as the menu does it: the question first
                menuProbe = n
                trash()
                menuProbe = nil
            } else if step.hasPrefix("menu:"), let menu = outline.menu {   // what the menu on that row (none: the empty space) offers
                menuProbe = node(step.dropFirst(5))
                menuNeedsUpdate(menu)
                menuProbe = nil
                let shown = menu.items.filter { !$0.isHidden }.map { $0.isSeparatorItem ? "—" : $0.title }.joined(separator: " | ")
                FileHandle.standardError.write("menu \(step.dropFirst(5)): \(shown)\n".data(using: .utf8)!)
            }
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        renaming = nil
        control.abortEditing()
        (control.superview as? FileCell)?.endRename()
        refresh()
        return true
    }

    private func activate(row: Int) {
        guard let node = outline.item(atRow: row) as? FileNode else { return }
        if node.isDirectory {
            outline.isItemExpanded(node) ? outline.collapseItem(node) : outline.expandItem(node)
        } else if let review {
            review.open(node, focus: true)
        } else if onOpen?(node.url) != true {
            select(current)   // not opened: the selection goes back to the file on screen
        }
    }

    /// Debug: the visible rows, indented, as text.
    var visibleRows: [String] {
        (0..<outline.numberOfRows).compactMap { row in
            (outline.item(atRow: row) as? FileNode).map {
                let mark = $0.isDirectory ? status?.folderMark(of: $0.path).map { "•" + String($0) } : review?.change(for: $0)?.kind ?? status?.mark(of: $0.path).map(String.init)
                let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? FileCell
                let progress = cell?.showsProgress == true ? "  [loading]" : ""
                var shown = label($0)
                for part in (found[ObjectIdentifier($0)] ?? []).reversed() {   // the parts the search found, in {braces}
                    let ns = shown as NSString
                    shown = ns.replacingCharacters(in: part, with: "{" + ns.substring(with: part) + "}")
                }
                return String(repeating: "  ", count: outline.level(forRow: row)) + shown + ($0.isDirectory ? "/" : "") + progress
                    + ($0.size.map { "  " + FileCell.format($0) } ?? "") + (mark.map { "  [" + $0 + "]" } ?? "") + (outline.selectedRow == row ? "  <" : "")
            }
        }
    }

    /// Debug: the names the rows cut short — those AppKit shows whole in a tooltip over the row.
    var cutShortRows: [String] {
        outline.layoutSubtreeIfNeeded()
        return (0..<outline.numberOfRows).compactMap { row in
            guard let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? FileCell, cell.isCutShort,
                  let node = outline.item(atRow: row) as? FileNode else { return nil }
            return label(node)
        }
    }

    var filterSummary: String { "\(changedOnly) \(changesButton.isHiddenOrHasHiddenAncestor ? "hidden" : String(changesButton.on))" }
    var islandGeometry: String {
        let inset = scroll.contentInsets.bottom
        guard !island.isHidden else { return "off inset \(inset)" }
        let last = outline.numberOfRows - 1
        let clear = last < 0 || outline.convert(outline.rect(ofRow: last), to: view).minY >= island.frame.maxY
        return "inset \(inset) last \(clear ? "clear" : "covered")"
    }

    /// Debug: the outline itself, for drawing offscreen (the glass sidebar around it does not draw there).
    var outlineForSnapshot: NSView { outline }
    var footerForSnapshot: NSView? { review?.navigation ?? (gitBar.isHidden ? nil : gitBar) }

    /// Debug: what a click on the named path would do.
    func activate(path: String) {
        guard let root else { return }
        var node = root
        for part in path.split(separator: "/") {
            guard let next = node.loaded.first(where: { $0.name == part }) else { return }
            if node !== root { outline.expandItem(node) }
            node = next
        }
        activate(row: outline.row(forItem: node))
    }

    // MARK: NSOutlineView

    private func node(_ item: Any?) -> FileNode? { item as? FileNode ?? root }

    /// What each folder lists, kept until the tree is read again: compacting peeks into every folder of the list.
    private var lists = [ObjectIdentifier: [FileNode]]()
    private var compact = Settings.treeCompactFolders

    // Going up exposes siblings outside the chosen project. Keep the new root and the
    // path back to the editor shallow, including when restoring a window at home.
    private var shallowRoot = false
    private var revealPath: String?

    private static let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path

    static func isHomeOrAncestor(_ path: String) -> Bool {
        path == "/" || path == home || home.hasPrefix(path + "/")
    }

    private func shouldCompact(_ node: FileNode) -> Bool {
        guard compact else { return false }
        if review != nil { return true }
        if node === root { return !shallowRoot }
        return !Self.isHomeOrAncestor(node.path) && revealPath?.hasPrefix(node.path + "/") != true
    }

    private func listed(_ node: FileNode) -> [FileNode] {
        guard shouldCompact(node) else { return node.loaded }
        if let known = lists[ObjectIdentifier(node)] { return known }
        let list = node.listed(compact: true)
        lists[ObjectIdentifier(node)] = list
        return list
    }

    /// The row's name: a compacted folder's is its path from the folder the row is in, "src/main/java".
    private func label(_ node: FileNode) -> String {
        return compact ? node.chain ?? node.name : node.name
    }

    /// The folders being read. A folder opens empty at once and fills when its list has come: reading a big
    /// one on the main thread would hold the whole window still for as long as it takes.
    private var reading = [ObjectIdentifier: DispatchTime]()
    private var nextReadDelay = 0   // debug: hold the next result to exercise a slow folder

    private func waits(_ node: FileNode) -> Bool {
        guard let deadline = reading[ObjectIdentifier(node)], DispatchTime.now() >= deadline else { return false }
        return node === root || outline.isItemExpanded(node)
    }

    private func updateProgress(_ node: FileNode) {
        if node === root { upButton.busy = waits(node); return }
        let row = outline.row(forItem: node)
        if row >= 0, let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? FileCell {
            cell.showProgress(waits(node))
        }
    }

    private func read(_ node: FileNode) {
        let id = ObjectIdentifier(node)
        guard reading[id] == nil else { return }
        let deadline = DispatchTime.now() + (node === root ? 0.5 : 0.15)
        reading[id] = deadline
        let url = node.url, path = node.path, left = node.filter.leftOut, only = node.filter.only, showHidden = node.filter.showHidden, compact = shouldCompact(node)
        Trace.mark("tree: reading \(url.lastPathComponent)")
        let install: @MainActor @Sendable (FileNode.Scan) -> Void = { [weak self] scan in
            guard let self else { return }
            self.reading[id] = nil
            guard node.filter === self.root?.filter else { return }
            self.updateProgress(node)
            if showHidden != node.filter.showHidden || left?.ignored != node.filter.leftOut?.ignored
                || only?.files != node.filter.only?.files || only?.untrackedFolders != node.filter.only?.untrackedFolders {
                self.read(node)
                return
            }
            Trace.mark("tree: \(scan.entries.count) entries read, installing")
            defer { Trace.mark("tree: shown") }
            node.install(scan)
            self.lists[id] = nil
            self.selecting = true
            if node === self.root { self.outline.reloadData() }
            else if self.outline.row(forItem: node) >= 0, self.outline.isItemExpanded(node) {
                self.outline.reloadItem(node, reloadChildren: true)
            }
            // The open file is somewhere under this folder: now it can be found and shown.
            if let current = self.current, node === self.root || current.resolvingSymlinksInPath().path.hasPrefix(node.path + "/") { self.select(current) }
            self.selecting = false
            if node === self.root, self.changedOnly { self.expandAll(in: nil) }
            // The first letters can arrive while a newly opened folder is still being read.
            if !self.query.isEmpty { self.searchChanged() }
            else if node === self.root { self.restyle() }
        }
        let delay = nextReadDelay
        nextReadDelay = 0
        DispatchQueue.global(qos: .userInitiated).async {
            let scan = FileNode.scan(url, path: path, leftOut: left, only: only, compact: compact, showHidden: showHidden)
            if delay > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay)) { install(scan) } }
            else { DispatchQueue.main.async { install(scan) } }
        }
        DispatchQueue.main.asyncAfter(deadline: deadline) { [weak self, weak node] in
            guard let self, let node, self.reading[id] == deadline else { return }
            self.updateProgress(node)
        }
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = node(item) else { return 0 }
        if node.children == nil { read(node); return 0 }
        return listed(node).count
    }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { listed(node(item)!)[index] }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? FileNode)?.isDirectory ?? false }

    /// A row carries the lines of the folders it is in, as IDEA draws them: one down from each folder's chevron.
    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("row")
        let view = outlineView.makeView(withIdentifier: id, owner: self) as? GuideRowView ?? GuideRowView()
        view.identifier = id
        let level = outlineView.level(forItem: item)
        view.showsGuides = showsGuides
        view.guides = (0..<max(level, 0)).map { outline.guideX($0) }
        return view
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? FileNode else { return nil }
        let id = NSUserInterfaceItemIdentifier(node.isDirectory ? (review == nil ? "folderCell" : "revisionFolder") : "cell")
        let cell = outlineView.makeView(withIdentifier: id, owner: self) as? FileCell ?? FileCell(identifier: id, rootTarget: node.isDirectory && review == nil ? self : nil)
        configure(cell, for: node)
        return cell
    }

    private func configure(_ cell: FileCell, for node: FileNode) {
        cell.configure(node, status, label(node), font: treeFont, revisionMark: review?.change(for: node)?.kind.first,
                       reading: waits(node), found: found[ObjectIdentifier(node)] ?? [])
    }
}

/// A row that draws, under everything else in it, a hairline at each x it is given: the folders it is inside.
private final class GuideRowView: NSTableRowView {
    override var isSelected: Bool {
        didSet {
            // Selection can arrive before AppKit has installed the column.
            for case let cell as FileCell in subviews { cell.showRootButton(isSelected) }
        }
    }

    var showsGuides = true { didSet { if showsGuides != oldValue { needsDisplay = true } } }
    var guides = [CGFloat]() { didSet { if guides != oldValue { needsDisplay = true } } }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        guard showsGuides, !guides.isEmpty else { return }
        let hair = 1 / (window?.backingScaleFactor ?? 2)
        NSColor.labelColor.withAlphaComponent(0.14).setFill()
        for x in guides { NSRect(x: (x - hair / 2).rounded(.down) + (hair < 1 ? 0.5 : 0), y: 0, width: hair, height: bounds.height).fill() }
    }
}

enum GitColors {
    private static func adaptive(_ light: Int, _ dark: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
    }
    static let added = adaptive(0x1A7F37, 0x3FB950), modified = adaptive(0x2860B0, 0x58A6FF), deleted = adaptive(0xB42318, 0xF85149)
}

/// What a search found, marked as IDEA marks it: black on yellow, the same on a chosen row and in the dark —
/// the tree's speed search and the search panel's rows alike.
extension NSColor {
    static let foundFill = NSColor(srgbRed: 1, green: 0.84, blue: 0.25, alpha: 1)
}

/// A row of the tree: icon and name, then the file's size and, in a gutter of its own so the sizes line up,
/// its git mark — or a dot for a folder with changes inside.
private final class FileCell: NSTableCellView {
    private let icon = NSImageView()
    private let spinner: NSProgressIndicator = {
        let s = NSProgressIndicator()
        s.style = .spinning
        s.controlSize = .small
        s.isDisplayedWhenStopped = false
        s.isHidden = true
        s.translatesAutoresizingMaskIntoConstraints = false
        return s
    }()
    private let name = NSTextField(labelWithString: "")
    private let meta = NSTextField(labelWithString: "")
    private let mark = NSTextField(labelWithString: "")
    private let dot = NSView()

    static func format(_ bytes: Int64) -> String {
        let kibibyte = 1024, mebibyte = kibibyte * kibibyte
        if bytes < kibibyte { return String(localized: .sizeBytes(Int(bytes))) }
        if bytes < mebibyte { return String(localized: .sizeKilobytes(Double(bytes) / Double(kibibyte))) }
        return String(localized: .sizeMegabytes(Double(bytes) / Double(mebibyte)))
    }

    /// Today's files by the clock, older ones by the day, last year's and before by the year too.
    static func format(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return date.formatted(.dateTime.hour().minute()) }
        if calendar.component(.year, from: date) == calendar.component(.year, from: Date()) { return date.formatted(.dateTime.month(.abbreviated).day()) }
        return date.formatted(.dateTime.year().month(.abbreviated).day())
    }

    func beginRename(delegate: NSTextFieldDelegate, of plain: String) {
        name.stringValue = plain   // a compacted row shows a path; it is its last folder that is renamed
        name.isEditable = true
        showRootButton(false)
        name.isBordered = false
        name.drawsBackground = true
        name.backgroundColor = .textBackgroundColor
        name.textColor = .labelColor
        name.formatter = FileNameFormatter()
        name.delegate = delegate
        window?.makeFirstResponder(name)
        // The name without its extension is what usually changes.
        let stem = (name.stringValue as NSString).deletingPathExtension
        name.currentEditor()?.selectedRange = NSRange(location: 0, length: (stem.isEmpty ? name.stringValue : stem).utf16.count)
    }

    func endRename() {
        name.isEditable = false
        name.drawsBackground = false
        name.formatter = nil   // shown, a name is whatever is on disk (a script can make one with a line break in it)
        name.delegate = nil
        paint()
    }

    // What stands right of the name takes room only when it is there: a folder has no size, and without
    // changes inside no dot either, so its name runs to the edge of the row instead of losing its middle early.
    private lazy var beforeMeta = meta.leadingAnchor.constraint(greaterThanOrEqualTo: name.trailingAnchor, constant: 8)
    private lazy var beforeMark = mark.leadingAnchor.constraint(equalTo: meta.trailingAnchor, constant: 4)
    private lazy var markWidth = mark.widthAnchor.constraint(equalToConstant: 14)

    let rootButton: NSButton?

    var showsProgress: Bool { !spinner.isHidden }

    func showProgress(_ show: Bool) {
        guard show != showsProgress else { return }
        spinner.isHidden = !show
        icon.isHidden = show
        if show { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    }

    func showRootButton(_ show: Bool) {
        guard let rootButton else { return }
        let hidden = !show || name.isEditable
        rootButton.isHidden = hidden
        beforeMeta.constant = hidden ? (dot.isHidden ? 0 : 4) : 24
    }

    init(identifier: NSUserInterfaceItemIdentifier, rootTarget: FileTreeController?) {
        rootButton = rootTarget == nil ? nil : NSButton()
        super.init(frame: .zero)
        self.identifier = identifier
        addSubview(spinner)
        for view in [icon, name, meta, mark, dot] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        if let button = rootButton {
            let title = String(localized: .treeOpenAsRoot)
            button.image = NSImage(systemSymbolName: "arrow.up.to.line", accessibilityDescription: title)?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
            button.imagePosition = .imageOnly
            button.isBordered = false
            button.refusesFirstResponder = true
            button.toolTip = title
            button.setAccessibilityLabel(title)
            button.target = rootTarget
            button.action = #selector(FileTreeController.rootButtonClicked(_:))
            button.isHidden = true
            button.translatesAutoresizingMaskIntoConstraints = false
            addSubview(button)
            NSLayoutConstraint.activate([
                button.leadingAnchor.constraint(equalTo: name.trailingAnchor, constant: 2),
                button.widthAnchor.constraint(equalToConstant: 22),
                button.topAnchor.constraint(equalTo: topAnchor),
                button.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
        // Not the cell's imageView/textField: AppKit recolours those itself on selection; paint() does all of it.
        name.lineBreakMode = .byTruncatingMiddle
        name.allowsExpansionToolTips = true   // a name cut short shows whole over its row while the pointer is on it, as in Finder and IDEA
        name.maximumNumberOfLines = 1
        name.cell?.usesSingleLineMode = true
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        meta.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        meta.textColor = .secondaryLabelColor
        meta.setContentHuggingPriority(.required, for: .horizontal)
        meta.setContentCompressionResistancePriority(.required, for: .horizontal)
        mark.font = .monospacedSystemFont(ofSize: 11, weight: .semibold)
        mark.alignment = .center
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: TreeIcon.width),
            // Let compact rows shrink the image without moving the label or the disclosure target.
            icon.heightAnchor.constraint(lessThanOrEqualTo: heightAnchor, constant: -2),
            spinner.centerXAnchor.constraint(equalTo: icon.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
            spinner.widthAnchor.constraint(equalTo: spinner.heightAnchor),
            spinner.heightAnchor.constraint(lessThanOrEqualToConstant: 14),
            spinner.heightAnchor.constraint(lessThanOrEqualTo: heightAnchor, constant: -2),
            name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: TreeIcon.gap),
            name.centerYAnchor.constraint(equalTo: centerYAnchor),
            beforeMeta,
            meta.centerYAnchor.constraint(equalTo: centerYAnchor),
            beforeMark,
            markWidth,
            mark.centerYAnchor.constraint(equalTo: centerYAnchor),
            mark.trailingAnchor.constraint(equalTo: trailingAnchor),
            dot.centerXAnchor.constraint(equalTo: mark.centerXAnchor),
            dot.centerYAnchor.constraint(equalTo: centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 6),
            dot.heightAnchor.constraint(equalToConstant: 6),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        showRootButton((superview as? NSTableRowView)?.isSelected == true)
    }

    override func viewDidChangeEffectiveAppearance() { paint() }

    /// Everything, every time: a recycled cell keeps whatever it showed last.
    func configure(_ node: FileNode, _ status: Git.Status?, _ label: String, font: NSFont, revisionMark: Character? = nil, reading: Bool = false, found: [NSRange] = []) {
        if name.font != font {
            name.font = font
            let size = font.pointSize
            meta.font = .monospacedDigitSystemFont(ofSize: min(size, max(10, size - 3)), weight: .regular)
            mark.font = .monospacedSystemFont(ofSize: min(size, 11), weight: .semibold)
        }
        self.found = found
        showProgress(reading)
        let letter = node.isDirectory ? nil : revisionMark ?? status?.mark(of: node.path)
        // A folder takes the colour of what changed inside it, as git status lists it: green when all of it is new.
        let change = node.isDirectory ? status?.folderMark(of: node.path) : letter
        let color: NSColor? = change.map { $0 == "A" || $0 == "?" ? GitColors.added : $0 == "D" || $0 == "U" ? GitColors.deleted : GitColors.modified }
        // A name can hold a line break (a script's slip makes such a folder): shown as a mark, on the one line a row has.
        shownName = label.contains(where: \.isNewline) ? String(label.map { $0.isNewline ? "⏎" : $0 }) : label
        // Every file reads the same, whatever is in it; only what git ignores (build output, caches) is paler.
        let ignored = status?.isIgnored(node.path) == true
        nameColor = color ?? (ignored ? .tertiaryLabelColor : .labelColor)
        // A file whose name says what it is gets that kind's icon and colour; the rest are plain documents.
        let look = node.isDirectory ? nil : FileIcon.look(for: node.url)
        iconColor = ignored ? .tertiaryLabelColor : node.isDirectory ? FileIcon.folderTint : look?.tint ?? .secondaryLabelColor
        markColor = color
        iconImage = node.isDirectory ? FileIcon.folder : look?.image ?? FileIcon.document
        iconPlain = look?.plain
        switch Settings.treeDetail {
        case "none": meta.stringValue = ""
        case "date": meta.stringValue = node.modified.map(FileCell.format) ?? ""
        default: meta.stringValue = node.size.map(FileCell.format) ?? ""
        }
        meta.toolTip = node.modified.map { $0.formatted(date: .abbreviated, time: .shortened) }
        // The letters and dots are there only when asked for; without them their gutter is the name's.
        let marks = Settings.treeGitMarks
        mark.stringValue = marks ? letter.map(String.init) ?? "" : ""
        dot.isHidden = !(marks && node.isDirectory && status?.hasChanges(folder: node.path) == true)
        let sized = !meta.stringValue.isEmpty, marked = marks && (letter != nil || !dot.isHidden)
        if !node.isDirectory { beforeMeta.constant = sized ? 8 : marked ? 4 : 0 }
        beforeMark.constant = marks && sized ? 4 : 0
        markWidth.constant = marks && (sized || marked) ? 14 : 0   // (a file with a size keeps the gutter, so the sizes line up)
        paint()
    }

    /// The name does not fit its row: AppKit then has an expansion tooltip for it (allowsExpansionToolTips).
    var isCutShort: Bool { name.cell.map { $0.expansionFrame(withFrame: name.bounds, in: name) != .zero } ?? false }

    /// Debug: an offscreen window is never key, so its selection never counts as emphasized; pretend it does.
    private static let snapshotting = ProcessInfo.processInfo.environment["MODEST_SIDEBAR"] != nil
    private var nameColor = NSColor.labelColor, iconColor = NSColor.secondaryLabelColor, markColor: NSColor?
    private var iconImage: NSImage?, iconPlain: NSImage?   // a logo in its own colours, and in one for the selected row

    /// On the selected row's accent fill everything is white: the status colours do not read there.
    override var backgroundStyle: NSView.BackgroundStyle { didSet { paint() } }

    /// The name as shown, and the parts of it a search in the tree found: on yellow, in black, as IDEA marks them —
    /// the same on the selected row and in a dark theme.
    private var shownName = "", found = [NSRange](), tinted = false

    private func paint() {
        let row = superview as? NSTableRowView
        let selected = backgroundStyle == .emphasized || (row?.isSelected == true && (row?.isEmphasized == true || FileCell.snapshotting))
        rootButton?.contentTintColor = selected ? .white : .secondaryLabelColor
        showRootButton(row?.isSelected == true)
        let color = selected ? NSColor.white : nameColor
        name.textColor = color   // first: the found letters' own colour comes after it and stays
        if found.isEmpty {
            // The same letters can still carry the last search's tint: that is only dropped by setting them anew.
            if tinted || name.stringValue != shownName { name.stringValue = shownName; tinted = false }
        } else {
            tinted = true
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingMiddle
            let text = NSMutableAttributedString(string: shownName, attributes: [.font: name.font ?? NSFont.systemFont(ofSize: 13),
                                                                                 .paragraphStyle: style, .foregroundColor: color])
            for part in found where NSMaxRange(part) <= text.length {
                text.addAttributes([.backgroundColor: NSColor.foundFill, .foregroundColor: NSColor.black], range: part)
            }
            name.attributedStringValue = text
        }
        icon.image = selected ? iconPlain ?? iconImage : iconImage
        icon.contentTintColor = selected ? .white : iconColor
        meta.textColor = selected ? NSColor.white.withAlphaComponent(0.85) : .secondaryLabelColor
        mark.textColor = selected ? .white : markColor
        dot.layer?.backgroundColor = (selected ? NSColor.white : markColor ?? GitColors.modified).cgColor
    }
}

/// What the speed search has been typed, as IDEA shows it over its tree: a small framed box, red when nothing is found.
/// The field a file is renamed in — the tree's row, a tab — takes only what macOS takes in a name, as Finder's
/// does: no "/" (it divides a path), no ":" (Finder shows it as "/" and will not let one be typed), no control
/// characters, at most 255 bytes of UTF-8. A key or a paste that would break that is refused with a beep.
final class FileNameFormatter: Formatter {
    static func allows(_ name: String) -> Bool {
        name.utf8.count <= 255 && !name.unicodeScalars.contains { $0 == "/" || $0 == ":" || CharacterSet.controlCharacters.contains($0) }
    }

    override func string(for obj: Any?) -> String? { obj as? String }

    override func getObjectValue(_ obj: AutoreleasingUnsafeMutablePointer<AnyObject?>?, for string: String,
                                 errorDescription error: AutoreleasingUnsafeMutablePointer<NSString?>?) -> Bool {
        obj?.pointee = string as NSString
        return true
    }

    override func isPartialStringValid(_ partialString: String, newEditingString newString: AutoreleasingUnsafeMutablePointer<NSString?>?,
                                       errorDescription error: AutoreleasingUnsafeMutablePointer<NSString?>?) -> Bool {
        if FileNameFormatter.allows(partialString) { return true }
        NSSound.beep()
        return false
    }
}

private final class SearchPopup: NSView {
    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        shadow = NSShadow()
        layer?.shadowOpacity = 0.18
        layer?.shadowRadius = 4
        layer?.shadowOffset = CGSize(width: 0, height: -1)
        label.lineBreakMode = .byTruncatingHead   // (a narrow sidebar keeps the end, where the typing is)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 24),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ query: String, missed: Bool) {
        let text = NSMutableAttributedString()
        if let glass = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: String(localized: .searchField))?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .medium)) {
            let mark = NSTextAttachment()
            mark.image = glass
            mark.bounds = NSRect(x: 0, y: -1, width: glass.size.width, height: glass.size.height)
            text.append(NSAttributedString(attachment: mark))
            text.append(NSAttributedString(string: " "))
        }
        text.append(NSAttributedString(string: query, attributes: [.font: NSFont.systemFont(ofSize: 12),
                                                                   .foregroundColor: missed ? NSColor.notFound : NSColor.labelColor]))
        label.attributedStringValue = text
        isHidden = false
    }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        NSColor.controlBackgroundColor.setFill()
        box.fill()
        NSColor.labelColor.withAlphaComponent(0.2).setStroke()
        box.lineWidth = 1
        box.stroke()
    }

    // A click on it is not a click on the folder's name under it.
    override func mouseDown(with event: NSEvent) {}
}

/// A round button with a symbol in it, as the ones that head Safari's sidebar: a faint disc, darker under the pointer.
final class RoundButton: NSButton {
    private var hovering = false { didSet { needsDisplay = true } }
    /// The folder it leads to is being read: a wheel turns in the symbol's place.
    var busy = false {
        didSet {
            guard busy != oldValue else { return }
            if busy, wheel.superview == nil {
                wheel.style = .spinning
                wheel.controlSize = .small
                wheel.isDisplayedWhenStopped = false
                wheel.frame = NSRect(x: (bounds.width - 14) / 2, y: (bounds.height - 14) / 2, width: 14, height: 14)
                wheel.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
                addSubview(wheel)
            }
            if busy { wheel.startAnimation(nil) } else { wheel.stopAnimation(nil) }
            needsDisplay = true
        }
    }
    private let wheel = NSProgressIndicator()
    /// A switch that is on: the disc takes the accent colour.
    var on = false { didSet { if on != oldValue { needsDisplay = true } } }
    override var isEnabled: Bool { didSet { if isEnabled != oldValue { needsDisplay = true } } }

    private let flat: Bool
    private let showsHover: Bool

    init(symbol: String, label: String, flat: Bool = false, weight: NSFont.Weight = .semibold, showsHover: Bool = true, pointSize: CGFloat? = nil) {
        self.flat = flat
        self.showsHover = showsHover
        super.init(frame: .zero)
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: pointSize ?? (flat ? 11.5 : 10.5), weight: weight))
        isBordered = false
        title = ""
        setAccessibilityLabel(label)
        inkShift = image.map(RoundButton.inkShift) ?? .zero
    }

    /// How far the symbol's ink is off the middle of its image: a symbol is set on a text line, and "±" — a plus
    /// over a minus — stands low in it. The disc centres what is seen, not the box it came in.
    private var inkShift = NSPoint.zero
    private static func inkShift(of image: NSImage) -> NSPoint {
        let k = 4, w = Int(ceil(image.size.width)) * k, h = Int(ceil(image.size.height)) * k
        guard w > 0, h > 0, let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                                                        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: w * 4, bitsPerPixel: 32),
              let context = NSGraphicsContext(bitmapImageRep: rep), let data = rep.bitmapData else { return .zero }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        var x0 = w, x1 = -1, y0 = h, y1 = -1
        for y in 0..<h { for x in 0..<w where data[(y * w + x) * 4 + 3] > 40 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
        guard x1 >= x0, y1 >= y0 else { return .zero }
        // (the bitmap's rows run from the top; the view's y from the bottom)
        return NSPoint(x: (Double(w) - Double(x0 + x1 + 1)) / 2 / Double(k), y: (Double(y0 + y1 + 1) - Double(h)) / 2 / Double(k))
    }

    override var intrinsicContentSize: NSSize { NSSize(width: flat ? 24 : 21, height: 21) }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }   // a button's own would make the two discs of two sizes

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard showsHover else { return }
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = showsHover }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        if !flat || (isEnabled && (on || hovering || isHighlighted)) {
            if !isEnabled { NSColor.labelColor.withAlphaComponent(0.04).setFill() }
            else if on { NSColor.controlAccentColor.withAlphaComponent(isHighlighted ? 0.8 : 1).setFill() }
            else { NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.16 : hovering ? 0.11 : 0.07).setFill() }
            if flat {
                NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1.5), xRadius: 5, yRadius: 5).fill()
            } else {
                let side = min(bounds.width, bounds.height)
                NSBezierPath(ovalIn: NSRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)).fill()
            }
        }
        guard let image, !busy else { return }
        let tint = isEnabled && on ? NSColor.white : NSColor.labelColor.withAlphaComponent(0.8), size = image.size
        let tinted = NSImage(size: size, flipped: false) { rect in
            image.draw(in: rect)
            tint.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(in: NSRect(x: bounds.midX - size.width / 2 + inkShift.x, y: bounds.midY - size.height / 2 + inkShift.y, width: size.width, height: size.height),
                    from: .zero, operation: .sourceOver, fraction: isEnabled ? 1 : 0.3, respectFlipped: true, hints: nil)   // (a tint with alpha would not thin the symbol: it is laid over its ink)
    }
}
