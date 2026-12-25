import AppKit

private extension NSToolbarItem.Identifier {
    static let outline = NSToolbarItem.Identifier("outline")
    static let render = NSToolbarItem.Identifier("render")
    static let htmlOptions = NSToolbarItem.Identifier("htmlOptions")
    static let run = NSToolbarItem.Identifier("run")
    static let tableFormat = NSToolbarItem.Identifier("tableformat")
    static let addRow = NSToolbarItem.Identifier("addrow")
    static let fontPreview = NSToolbarItem.Identifier("fontPreview")
    static let model = NSToolbarItem.Identifier("model")
    static let picture = NSToolbarItem.Identifier("picture")
    static let treeOptions = NSToolbarItem.Identifier("treeOptions")
    static let scopes = NSToolbarItem.Identifier("scopes")
    static let sidebar = NSToolbarItem.Identifier("sidebar")   // ours, not the system's: its symbol comes a size too large
    static let search = NSToolbarItem.Identifier("search")
    static let tabs = NSToolbarItem.Identifier("tabs")
    static let errors = NSToolbarItem.Identifier("errors")
}

/// A toolbar button as the system draws one — its glass disc — but as the item's own view. The bar offers two
/// distances only: items side by side share one capsule, and its `.space` sets them a button's width apart.
/// A view of ours stands as near its neighbours as we make it wide.
final class DiscItem: NSToolbarItem {
    private let button = DiscItem.makeButton()
    private var spinner: NSProgressIndicator?

    func setBusy(_ busy: Bool) {
        guard busy != (spinner != nil) else { return }
        if busy {
            let indicator = NSProgressIndicator()
            indicator.style = .spinning
            indicator.controlSize = .small
            indicator.sizeToFit()
            indicator.frame.origin = NSPoint(x: button.bounds.midX - indicator.frame.width / 2,
                                             y: button.bounds.midY - indicator.frame.height / 2)
            button.image = nil
            button.addSubview(indicator)
            indicator.startAnimation(nil)
            spinner = indicator
        } else {
            spinner?.stopAnimation(nil)
            spinner?.removeFromSuperview()
            spinner = nil
            reshape()
        }
    }

    /// Set: a press opens it under the button, as a pull-down would.
    var menu: NSMenu?
    /// A menu made as the button is pressed. A pull-down normally adds an arrow beside its symbol.
    var onMenu: (() -> NSMenu?)? { didSet { reshape() } }
    var showsMenuArrow = true { didSet { reshape() } }
    private var width: NSLayoutConstraint!
    private static let side: CGFloat = 26, gap: CGFloat = 2, arrow: CGFloat = 13

    private func reshape() {
        let pullsDown = onMenu != nil && showsMenuArrow
        button.borderShape = pullsDown ? .capsule : .circle
        let w = DiscItem.side + (pullsDown ? DiscItem.arrow : 0)
        button.frame.size.width = w
        width.constant = w + DiscItem.gap
        button.image = pullsDown ? image.map(DiscItem.withArrow) : image
    }

    /// The symbol and, after it, the small arrow a pull-down carries.
    private static func withArrow(_ symbol: NSImage) -> NSImage {
        guard let chevron = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 7.5, weight: .bold)) else { return symbol }
        let space: CGFloat = 4, size = NSSize(width: symbol.size.width + space + chevron.size.width, height: max(symbol.size.height, chevron.size.height))
        let image = NSImage(size: size, flipped: false) { _ in
            symbol.draw(in: NSRect(x: 0, y: (size.height - symbol.size.height) / 2, width: symbol.size.width, height: symbol.size.height))
            chevron.draw(in: NSRect(x: symbol.size.width + space, y: (size.height - chevron.size.height) / 2, width: chevron.size.width, height: chevron.size.height))
            return true
        }
        image.isTemplate = symbol.isTemplate
        image.accessibilityDescription = symbol.accessibilityDescription
        return image
    }

    /// Opens the menu under the button, as a press on it does.
    func showMenu() {
        guard let menu = onMenu?() ?? menu else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 6), in: button)
    }

    static func makeButton() -> NSButton {
        let button = NSButton(frame: NSRect(x: 0, y: 0, width: side, height: side))
        button.bezelStyle = .glass
        button.borderShape = .circle
        button.imagePosition = .imageOnly
        button.title = ""
        return button
    }

    override init(itemIdentifier: NSToolbarItem.Identifier) {
        super.init(itemIdentifier: itemIdentifier)
        let side = DiscItem.side, gap = DiscItem.gap   // the bar adds some 7 pt of its own between two items
        button.target = self
        button.action = #selector(pressed)
        // In a plain view: a button handed over as it is gets the bar's capsule round it, shared with the next one.
        let box = NSView(frame: NSRect(x: 0, y: 0, width: side + gap, height: side))
        button.frame = NSRect(x: gap / 2, y: 0, width: side, height: side)
        box.addSubview(button)
        width = box.widthAnchor.constraint(equalToConstant: side + gap)
        width.isActive = true
        box.heightAnchor.constraint(equalToConstant: side).isActive = true
        view = box
        isBordered = false   // said outright: left unsaid, the bar draws its capsule round the lot
    }

    override var image: NSImage? { didSet { reshape() } }
    /// What the button opens is open: its symbol takes the accent colour, as a pressed-in toolbar button's does.
    /// What the button opens is open: the disc itself takes the accent colour, as a button pressed in. The symbol stays
    /// a template — on a tinted button the system draws it in the colour that reads there, in a window at the front or not.
    var isOn = false { didSet { button.bezelColor = isOn ? .controlAccentColor : nil } }
    // Kept here: an item whose view is not a control hands its action and target to nobody, and gives nil back.
    private var pressAction: Selector?
    private weak var pressTarget: AnyObject?
    override var action: Selector? { get { pressAction } set { pressAction = newValue } }
    override var target: AnyObject? { get { pressTarget } set { pressTarget = newValue } }
    override var toolTip: String? { didSet { button.toolTip = toolTip } }

    /// Debug: what a click on the button does.
    func press() { pressed() }

    @objc private func pressed() {
        if onMenu != nil || menu != nil { showMenu(); return }
        if let action { NSApp.sendAction(action, to: target, from: self) }
    }
}

/// The same Find strip searches the active document surface. Only source text can be replaced.
@MainActor protocol FindTarget: NSView {
    var matchCount: Int { get }
    var currentMatch: Int? { get }
    var searchIsValid: Bool { get }
    var searching: Bool { get }
    func setSearch(_ query: SearchQuery?)
    func findNext(backwards: Bool)
}

@MainActor protocol PreviewFindTarget: FindTarget {
    var onMatchesChange: (() -> Void)? { get set }
    var selectedText: String { get }
}

extension EditorView: FindTarget {
    var matchCount: Int { matches.count }
    func setSearch(_ query: SearchQuery?) { setSearch(query, scope: nil) }
}

/// The window toolbar, and the find strip that drops down under it on ⌘F or the magnifier: the search field,
/// IDEA's case / words / regex / in-selection, a "3/17" counter, previous and next, and — after ⌘R — replace.
/// The toolbar itself keeps only buttons: its width belongs to the file tabs.
@MainActor final class FindToolbar: NSObject, NSToolbarDelegate, NSSearchFieldDelegate, NSMenuDelegate {
    let toolbar = NSToolbar(identifier: "main")
    /// The strip; the root view shows it under the toolbar while a search is on.
    let strip = NSView()
    static let stripHeight: CGFloat = 36
    /// The editor of the tab on screen: what is searched.
    var editor: EditorView {
        didSet {
            oldValue.onMatchesChange = nil
            editor.onMatchesChange = { [weak self] in self?.updateCounter() }
        }
    }
    private var page: (any PreviewFindTarget)?
    private var target: any FindTarget {
        if let page { return page }
        return editor
    }

    func showPage(_ canvas: (any PreviewFindTarget)?) {
        guard canvas !== page else { return }
        if isActive { target.setSearch(nil) }
        page?.onMatchesChange = nil
        page = canvas
        options.caseOnly = canvas is HTMLPreview
        let html = canvas as? HTMLPreview
        htmlOptionsItem.isHidden = html == nil
        htmlOptionsItem.isOn = html?.options.javaScript == true
        htmlOptionsItem.toolTip = htmlOptionsItem.isOn ? String(localized: .htmlScriptsActive) : htmlOptionsItem.label
        canvas?.onMatchesChange = { [weak self] in self?.updateCounter() }
        if isActive {
            setActive(true, replace: false)
            push(force: true)
            field.window?.makeFirstResponder(field)
        }
    }

    /// The tab strip, sidebar and Find stay in place while the document controls give way to a diff.
    private weak var documentPicture: PictureCanvas?
    private weak var reviewPicture: PictureCanvas?

    func showReviewPicture(_ canvas: PictureCanvas?) {
        reviewPicture = canvas
        if showingDiff { bindPicture(canvas) }
    }

    var showingDiff = false {
        didSet {
            guard showingDiff != oldValue else { return }
            if showingDiff {
                for item in [errorsItem, runItem, tableFormatItem, addRowItem, renderItem, outlineItem] { item.isHidden = true }
            }
            bindPicture(showingDiff ? reviewPicture : documentPicture)
            for item in toolbar.items where item.itemIdentifier == .model || item.itemIdentifier == .fontPreview {
                item.isHidden = showingDiff
            }
        }
    }

    /// The open files, in the middle of the toolbar.
    let tabs = TabStrip()
    private let tabsItem = NSToolbarItem(itemIdentifier: .tabs)
    /// There while the file has syntax errors: a red mark that opens the list of them; choosing one goes to it.
    private let errorsItem = DiscItem(itemIdentifier: .errors)
    private let searchItem = DiscItem(itemIdentifier: .search)
    private let field = NSSearchField()
    private let options = SearchOption.control(includesSelection: false)
    private let nav = NSSegmentedControl(images: [NSImage(systemSymbolName: "chevron.up", accessibilityDescription: String(localized: .toolbarPrevious))!,
                                                  NSImage(systemSymbolName: "chevron.down", accessibilityDescription: String(localized: .toolbarNext))!],
                                         trackingMode: .momentary, target: nil, action: nil)
    private let replaceActions = NSSegmentedControl(labels: [String(localized: .toolbarReplace), String(localized: .searchReplaceAll)], trackingMode: .momentary, target: nil, action: nil)
    /// Shown for Markdown files only: opens the headings tree.
    let outlineItem = DiscItem(itemIdentifier: .outline)
    let renderItem = DiscItem(itemIdentifier: .render)
    let htmlOptionsItem = DiscItem(itemIdentifier: .htmlOptions)
    /// Shown over a script: runs it in the terminal.
    let runItem = DiscItem(itemIdentifier: .run)
    /// Shown while a CSV file is a table: a new row under the cursor's.
    let tableFormatItem = DiscItem(itemIdentifier: .tableFormat)
    let addRowItem = DiscItem(itemIdentifier: .addRow)
    /// Shown while a picture is: the whole of it or its real size, the chessboard under it, its pixels' grid — one island
    /// with the middle two staying pressed while they are on. (Zooming by steps is the View menu's and the keys'.)
    private let pictureSwitches: NSSegmentedControl = {
        let symbols = ["1.magnifyingglass", "checkerboard.rectangle", "grid", "info.circle"]
        let labels = [String(localized: .pictureActualSize), String(localized: .pictureChessboard), String(localized: .pictureGrid), String(localized: .pictureInfo)]
        let control = NSSegmentedControl(images: zip(symbols, labels).map { FindToolbar.symbol($0, $1, size: 11) ?? NSImage() }, trackingMode: .selectAny, target: nil, action: nil)
        // The bar's own group sets each segment some 60 pt wide; these are as wide as the disc buttons beside them.
        for (i, help) in [String(localized: .pictureFitHelp), String(localized: .pictureChessboardHelp), String(localized: .pictureGridHelp), String(localized: .pictureInfoHelp)].enumerated() {
            control.setWidth(28, forSegment: i)
            control.setToolTip(help, forSegment: i)
        }
        return control
    }()
    private lazy var pictureItem: NSToolbarItem = {
        let item = NSToolbarItem(itemIdentifier: .picture)
        pictureSwitches.target = self
        pictureSwitches.action = #selector(pictureAction(_:))
        item.view = pictureSwitches
        item.label = String(localized: .pictureActualSize)
        item.isHidden = true
        return item
    }()
    private weak var picture: PictureCanvas?

    /// Which switches stood pressed when the picture's state was last put on them: a press is the one that differs.
    /// (Not read against the picture itself — a switch set before the bar has built the item does not always take.)
    private var picturePressed = [false, false, false, false]
    private var pictureInfo: Popup.Drop?
    private var infoRequest: UUID?
    private var infoSections = [PictureInfo.Section]()
    var pictureToolsVisible: Bool { !pictureItem.isHidden }
    var infoSummary: String { PictureInfo.summary(infoSections) }

    @objc private func pictureAction(_ sender: NSSegmentedControl) {
        guard let picture, let index = (0..<4).first(where: { sender.isSelected(forSegment: $0) != picturePressed[$0] }) else { return }
        switch index {
        case 0: picture.toggleFit()   // a press, not a switch: it does not stay in
        case 1: picture.chessboard.toggle()
        case 2: picture.grid.toggle()
        default: showInfo(of: picture)
        }
        bindPicture(picture)
    }

    /// The file's facts and metadata, dropped from the island; a second press takes them away.
    private func showInfo(of picture: PictureCanvas) {
        if let shown = pictureInfo, shown.isShown { shown.close(); return }
        guard let pair = picture.comparison else { presentInfo(PictureInfo.read(picture.url)); return }
        if infoRequest != nil { infoRequest = nil; return }
        let request = UUID()
        infoRequest = request
        Git.queue.async { [weak self] in
            let sections = pair.info()
            DispatchQueue.main.async { [weak self] in
                guard let self, infoRequest == request else { return }
                infoRequest = nil
                if !sections.isEmpty { presentInfo(sections) }
            }
        }
    }

    private func presentInfo(_ sections: [PictureInfo.Section]) {
        infoSections = sections
        let drop = Popup.Drop(content: PictureInfoController(sections: sections))
        drop.onClose = { [weak self, weak drop] in
            guard let self, pictureInfo === drop else { return }
            pictureInfo = nil
            infoSections = []
        }
        pictureInfo = drop
        drop.show(under: pictureSwitches.bounds, of: pictureSwitches, trailing: true)
    }
    var pictureInfoShown: Bool { pictureInfo?.isShown == true }

    /// Debug: what a press on a picture button does — "picturefit", "picturechess", "picturegrid", "pictureinfo".
    func pressPicture(_ name: String) {
        guard pictureToolsVisible, let index = ["picturefit", "picturechess", "picturegrid", "pictureinfo"].firstIndex(of: name) else { return }
        pictureSwitches.setSelected(!pictureSwitches.isSelected(forSegment: index), forSegment: index)
        pictureAction(pictureSwitches)
    }

    // Over the sidebar, beside its toggle: expand or collapse the selected folder, and what the rows show.
    // Plain items side by side, not a group: the toolbar puts neighbours on one island, with no rule between them.
    private let counter = NSTextField(labelWithString: "")
    private let replaceField = NSTextField()
    private var pushed: SearchQuery?
    private var replaceVisible = false
    private(set) var isActive = false
    /// The strip came or went: the root view makes room for it.
    var onShown: ((Bool) -> Void)?

    init(editor: EditorView) {
        self.editor = editor
        super.init()
        field.placeholderString = String(localized: .searchField)
        field.delegate = self
        field.target = self
        field.action = #selector(fieldAction)
        (field.cell as? NSSearchFieldCell)?.sendsWholeSearchString = true
        field.recentsAutosaveName = "FindRecents"
        let recents = NSMenu(title: String(localized: .toolbarRecent))
        recents.addItem(withTitle: String(localized: .toolbarRecentSearches), action: nil, keyEquivalent: "").tag = NSSearchField.recentsTitleMenuItemTag
        recents.addItem(withTitle: "", action: nil, keyEquivalent: "").tag = NSSearchField.recentsMenuItemTag
        recents.addItem(.separator())
        recents.addItem(withTitle: String(localized: .toolbarClearRecentSearches), action: nil, keyEquivalent: "").tag = NSSearchField.clearRecentsMenuItemTag
        field.searchMenuTemplate = recents
        field.controlSize = .small
        field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)

        options.target = self; options.action = #selector(optionChanged)
        options.toolTip = String(localized: .searchOptionsHelp)
        nav.target = self; nav.action = #selector(navigate)
        nav.toolTip = String(localized: .searchNavigationHelp)
        replaceActions.target = self; replaceActions.action = #selector(replaceAction)
        for control in [nav, replaceActions] as [NSControl] { control.controlSize = .small; control.font = .systemFont(ofSize: NSFont.smallSystemFontSize) }

        counter.textColor = .secondaryLabelColor
        counter.alignment = .center
        counter.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        counter.widthAnchor.constraint(greaterThanOrEqualToConstant: 56).isActive = true

        replaceField.placeholderString = String(localized: .toolbarReplace)
        replaceField.delegate = self
        replaceField.bezelStyle = .roundedBezel
        replaceField.controlSize = .small
        replaceField.font = .systemFont(ofSize: NSFont.smallSystemFontSize)

        // One row, from the left. No Done: the magnifier above, lit while the strip is open, and Esc close it.
        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [field, options, counter, nav, replaceField, replaceActions, gap])
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        strip.addSubview(row)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        replaceField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: strip.leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: strip.trailingAnchor, constant: -10),
            row.centerYAnchor.constraint(equalTo: strip.centerYAnchor),
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 140),
            field.widthAnchor.constraint(lessThanOrEqualToConstant: 280),
            replaceField.widthAnchor.constraint(equalTo: field.widthAnchor),
        ])
        for view in [replaceField, replaceActions] { view.isHidden = true }

        tabs.frame = NSRect(x: 0, y: 0, width: 400, height: 24)
        tabsItem.view = tabs
        tabsItem.minSize = NSSize(width: 120, height: 24)     // deprecated, and still the only way to say "all the
        tabsItem.maxSize = NSSize(width: 10000, height: 24)   // room the buttons leave": constraints overflow the toolbar
        tabsItem.label = String(localized: .menuTabs)
        tabsItem.isBordered = false

        // Drawn red here: the toolbar tints a template image its own grey.
        if let mark = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: String(localized: .toolbarSyntaxErrors))?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)) {
            let red = NSImage(size: mark.size, flipped: false) { rect in
                mark.draw(in: rect)
                NSColor.systemRed.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            red.isTemplate = false
            red.accessibilityDescription = String(localized: .toolbarSyntaxErrors)
            errorsItem.image = red
        }
        errorsItem.label = String(localized: .toolbarErrors)
        errorsItem.isHidden = true
        errorsItem.menu = NSMenu()
        errorsItem.menu?.delegate = self

        searchItem.image = FindToolbar.symbol("magnifyingglass", String(localized: .menuFind), size: 10.5)
        searchItem.label = String(localized: .menuFind)
        searchItem.toolTip = String(localized: .searchFindHelp)
        searchItem.target = self
        searchItem.action = #selector(toggleFind(_:))

        outlineItem.image = FindToolbar.symbol("list.bullet", String(localized: .commandFileStructure), size: 10.5)   // Books' Table of Contents
        outlineItem.label = String(localized: .commandFileStructure)
        outlineItem.toolTip = String(localized: .toolbarOutlineHelp)
        outlineItem.action = #selector(AppDelegate.showOutline(_:))
        outlineItem.isHidden = true
        runItem.image = FindToolbar.symbol("play.fill", String(localized: .commandRun), size: 11)   // Xcode's: a template, the toolbar's own ink
        runItem.label = String(localized: .commandRun)
        runItem.action = #selector(AppDelegate.runFile(_:))
        runItem.isHidden = true
        addRowItem.image = FindToolbar.symbol("plus", String(localized: .sheetAddRowBelow), size: 11)
        addRowItem.label = String(localized: .sheetAddRowBelow)
        addRowItem.toolTip = String(localized: .toolbarAddRowHelp)
        addRowItem.action = #selector(AppDelegate.addTableRow(_:))
        addRowItem.isHidden = true
        tableFormatItem.label = String(localized: .sheetFormat)
        tableFormatItem.toolTip = tableFormatItem.label
        tableFormatItem.image = FindToolbar.symbol("slider.horizontal.3", tableFormatItem.label)
        tableFormatItem.isHidden = true
        renderItem.label = String(localized: .commandToggleRenderMarkdown)
        renderItem.action = #selector(AppDelegate.toggleRenderMarkdown(_:))
        renderItem.isHidden = true
        htmlOptionsItem.label = String(localized: .htmlOptions)
        htmlOptionsItem.image = FindToolbar.symbol("slider.horizontal.3", htmlOptionsItem.label)
        htmlOptionsItem.onMenu = { [weak self] in (self?.page as? HTMLPreview)?.optionsMenu() }
        htmlOptionsItem.isHidden = true
        showRendering()
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        editor.onMatchesChange = { [weak self] in self?.updateCounter() }
    }

    // MARK: NSToolbarDelegate

    /// The buttons are `DiscItem`s, an island each: no spaces between them, the bar's own would set them a button's width apart.
    private var order: [NSToolbarItem.Identifier] { [.tabs, .errors, .run, .addRow, .tableFormat, .picture, .htmlOptions, .render, .outline, .search] }

    /// The picture's buttons, there while a picture is shown, and what they say of it: the two switches pressed while on,
    /// the first showing what a press of it gives — the real size, or the whole picture.
    func showPicture(_ picture: PictureCanvas?) {
        documentPicture = picture
        if !showingDiff { bindPicture(picture) }
    }

    private func bindPicture(_ picture: PictureCanvas?) {
        if self.picture !== picture || picture == nil {
            infoRequest = nil
            pictureInfo?.close()
        }
        self.picture = picture
        let reviewingImage = showingDiff && picture != nil
        if reviewingImage, isActive { close() }
        searchItem.isHidden = reviewingImage
        pictureItem.isHidden = picture == nil
        guard let picture else { return }
        _ = pictureItem
        pictureSwitches.setSelected(false, forSegment: 0)
        pictureSwitches.setSelected(picture.chessboard, forSegment: 1)
        pictureSwitches.setSelected(picture.grid, forSegment: 2)
        pictureSwitches.setSelected(false, forSegment: 3)
        picturePressed = (0..<4).map { pictureSwitches.isSelected(forSegment: $0) }
        let actual = picture.offersActualSize, label = actual ? String(localized: .pictureActualSize) : String(localized: .pictureFit)
        if pictureSwitches.image(forSegment: 0)?.accessibilityDescription != label {
            pictureSwitches.setImage(FindToolbar.symbol(actual ? "1.magnifyingglass" : "arrow.down.right.and.arrow.up.left", label, size: 11), forSegment: 0)
        }
    }

    private weak var fontPreview: FontCanvas?
    private lazy var fontControls: DiscItem = {
        let item = DiscItem(itemIdentifier: .fontPreview)
        item.label = String(localized: .fontOptions)
        item.toolTip = item.label
        item.image = FindToolbar.symbol("textformat", item.label)
        item.onMenu = { [weak self] in self?.fontPreview?.optionsMenu() }
        return item
    }()

    func showFont(_ canvas: FontCanvas?) {
        guard canvas?.ready == true else {
            fontPreview = nil
            if let i = toolbar.items.firstIndex(where: { $0.itemIdentifier == .fontPreview }) { toolbar.removeItem(at: i) }
            return
        }
        fontPreview = canvas
        if !toolbar.items.contains(where: { $0.itemIdentifier == .fontPreview }),
           let i = toolbar.items.firstIndex(where: { $0.itemIdentifier == .render }) {
            toolbar.insertItem(withItemIdentifier: .fontPreview, at: i)
            fontControls.isHidden = showingDiff
        }
    }

    private weak var model: ModelCanvas?
    private lazy var modelControls: DiscItem = {
        let item = DiscItem(itemIdentifier: .model)
        item.label = String(localized: .modelViews)
        item.toolTip = item.label
        item.showsMenuArrow = false
        item.onMenu = { [weak self] in self?.model?.displayMenu() }
        item.image = FindToolbar.symbol("square.split.2x2", item.label)
        return item
    }()

    func showModel(_ canvas: ModelCanvas?) {
        guard let canvas, canvas.ready else {
            model = nil
            if let i = toolbar.items.firstIndex(where: { $0.itemIdentifier == .model }) { toolbar.removeItem(at: i) }
            return
        }
        if model === canvas { return }
        model = canvas
        if !toolbar.items.contains(where: { $0.itemIdentifier == .model }),
           let i = toolbar.items.firstIndex(where: { $0.itemIdentifier == .render }) {
            toolbar.insertItem(withItemIdentifier: .model, at: i)
            modelControls.isHidden = showingDiff
        }
    }

    func pressModel(_ key: String) {
        guard toolbar.items.contains(where: { $0.itemIdentifier == .model }) else { return }
        guard let menu = modelControls.onMenu?() else { return }
        if let i = menu.items.firstIndex(where: { $0.representedObject as? String == key }) {
            menu.performActionForItem(at: i)
        }
    }

    var htmlMode: Bool? { didSet { if htmlMode != oldValue { showRendering() } } }
    var rendersModel = false { didSet { if rendersModel != oldValue { showRendering() } } }

    /// Markup's angle brackets, struck out while Markdown is shown without its markup, whole while it is shown as written.
    /// The file on screen is CSV or TSV: the button is a table's, filled while the table is shown.
    var rendersTable = false { didSet { if rendersTable != oldValue { showRendering() } } }

    func showRendering() {
        if let htmlMode {
            let help = htmlMode ? String(localized: .htmlSource) : String(localized: .htmlPreview)
            renderItem.image = FindToolbar.symbol(htmlMode ? "chevron.left.forwardslash.chevron.right" : "globe", help)
            renderItem.toolTip = help
            return
        }
        let on = Settings.renderMarkdown
        if rendersModel {
            renderItem.image = FindToolbar.symbol(on ? "chevron.left.forwardslash.chevron.right" : "cube", on ? String(localized: .modelSource) : String(localized: .modelPreview))
            renderItem.toolTip = on ? String(localized: .modelSource) : String(localized: .modelPreview)
            return
        }
        if rendersTable {
            renderItem.image = FindToolbar.symbol(on ? "tablecells.fill" : "tablecells", String(localized: .commandToggleRenderMarkdown), size: 11)
            renderItem.toolTip = on ? String(localized: .toolbarTableOnHelp) : String(localized: .toolbarTableOffHelp)
            return
        }
        renderItem.image = FindToolbar.markupImage(struck: on)
        renderItem.toolTip = on ? String(localized: .toolbarShowSourceHelp) : String(localized: .toolbarShowRenderedHelp)
    }

    /// A button's symbol a size down from what the toolbar would make it: in the low bar the system's own are too heavy for their discs.
    /// A symbol that fills its box (a framed sidebar, a star) is taken smaller still, to weigh what the magnifier does.
    static func symbol(_ name: String, _ label: String, size: CGFloat = 12) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: label)?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .regular))
    }

    /// Our own drawing: the system has "</>" but not a struck-out one. A template, so the toolbar tints it.
    static func markupImage(struck: Bool, label: String = String(localized: .commandToggleRenderMarkdown)) -> NSImage {
        let image = NSImage(size: NSSize(width: 17, height: 13), flipped: false) { _ in
            let fit = NSAffineTransform()
            fit.scale(by: 17.0 / 21)   // drawn on 21 by 16, shown a size down like the other buttons' symbols
            fit.concat()
            let brackets = NSBezierPath()
            brackets.move(to: NSPoint(x: 6, y: 12.5)); brackets.line(to: NSPoint(x: 1.6, y: 8)); brackets.line(to: NSPoint(x: 6, y: 3.5))
            brackets.move(to: NSPoint(x: 15, y: 12.5)); brackets.line(to: NSPoint(x: 19.4, y: 8)); brackets.line(to: NSPoint(x: 15, y: 3.5))
            brackets.lineWidth = 1.7
            brackets.lineCapStyle = .round
            brackets.lineJoinStyle = .round
            NSColor.black.setStroke()
            brackets.stroke()
            if struck {
                let strike = NSBezierPath()
                // From the top left down, as the system strikes its symbols out: the other way it would read as "</>".
                strike.move(to: NSPoint(x: 7.2, y: 15)); strike.line(to: NSPoint(x: 13.8, y: 1)) // steep, through the gap between the brackets
                strike.lineCapStyle = .round
                // A gap either side of the stroke, as the system's struck-out symbols have: the line reads as lying over the brackets.
                NSGraphicsContext.current?.compositingOperation = .destinationOut
                strike.lineWidth = 3.6
                strike.stroke()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                strike.lineWidth = 1.7
                strike.stroke()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = label
        return image
    }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { order }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        FindToolbar.sidebarItems + [.fontPreview, .model, .tabs, .flexibleSpace, .errors, .space, .run, .addRow, .tableFormat, .picture, .htmlOptions, .render, .outline, .search]   // the sidebar's items are inserted when a folder is opened
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case .outline: return outlineItem
        case .render: return renderItem
        case .htmlOptions: return htmlOptionsItem
        case .run: return runItem
        case .tableFormat: return tableFormatItem
        case .addRow: return addRowItem
        case .fontPreview: return fontControls
        case .model: return modelControls
        case .picture: return pictureItem
        case .sidebar:
            let item = NSToolbarItem(itemIdentifier: .sidebar)
            item.image = FindToolbar.symbol("sidebar.left", String(localized: .commandToggleSidebar), size: 10.5)
            item.label = String(localized: .commandToggleSidebar)
            item.toolTip = String(localized: .toolbarSidebarHelp)
            item.isBordered = true
            item.action = #selector(AppDelegate.toggleProjectFiles(_:))
            return item
        case .treeOptions:   // in the bar, not in the folder's row: it says how everything under it is shown
            let item = NSMenuToolbarItem(itemIdentifier: .treeOptions)
            item.image = FindToolbar.symbol("ellipsis", String(localized: .toolbarShow))
            item.label = String(localized: .toolbarShow)
            item.toolTip = String(localized: .toolbarWhatTheFileListShows)
            item.isBordered = true
            item.showsIndicator = false
            item.menu = FileTreeController.optionsMenu()
            return item
        case .scopes:   // the folders kept to come back to; the app's delegate fills the menu as it opens
            let item = NSMenuToolbarItem(itemIdentifier: .scopes)
            item.image = FindToolbar.symbol("star", String(localized: .toolbarScopes), size: 10.5)
            item.label = String(localized: .toolbarScopes)
            item.toolTip = String(localized: .toolbarScopes)
            item.isBordered = true
            item.showsIndicator = true   // a pull-down of its own, as Finder's Group button: the arrow also keeps it out of the "…"'s capsule
            item.menu = scopesMenu
            return item
        case .search: return searchItem
        case .tabs: return tabsItem
        case .errors: return errorsItem
        default: return nil
        }
    }

    /// What sits over the sidebar, left to right; put at the start of the toolbar when a folder is opened.
    static let sidebarItems: [NSToolbarItem.Identifier] = [.sidebar, .flexibleSpace, .scopes, .treeOptions, .sidebarTrackingSeparator]
    let scopesMenu = NSMenu(title: String(localized: .toolbarScopes))

    // MARK: Errors

    /// `status`: what the editor says of its errors ("13 errors", or the one under the caret); nil hides the button.
    func showErrors(_ status: String?) {
        errorsItem.isHidden = status == nil
        errorsItem.toolTip = status
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let menuLimit = 60
        let all = editor.errorList
        for (i, error) in all.prefix(menuLimit).enumerated() {
            let item = menu.addItem(withTitle: "", action: #selector(pickError(_:)), keyEquivalent: "")
            let title = NSMutableAttributedString(string: "\(error.line + 1):\(error.column + 1)  ", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor])
            title.append(NSAttributedString(string: error.message, attributes: [.font: NSFont.menuFont(ofSize: 13)]))
            item.attributedTitle = title
            item.target = self
            item.tag = i
        }
        if all.count > menuLimit { menu.addItem(withTitle: String(localized: .toolbarMoreErrors(all.count - menuLimit)), action: nil, keyEquivalent: "") }
    }

    @objc private func pickError(_ sender: NSMenuItem) {
        let all = editor.errorList
        guard all.indices.contains(sender.tag) else { return }
        editor.goTo(line: all[sender.tag].line + 1, column: all[sender.tag].column + 1)
        editor.window?.makeFirstResponder(editor)
    }

    /// The buttons over the sidebar go with it; the Scopes one is there only once some folder has been made a scope.
    func showTreeOptions(_ shown: Bool) {
        sidebarShown = shown
        applyScopes()
    }
    private var sidebarShown = true
    var hasScopes = false { didSet { applyScopes() } }
    private func applyScopes() {
        for item in toolbar.items {
            if item.itemIdentifier == .treeOptions { item.isHidden = !sidebarShown }
            if item.itemIdentifier == .scopes { item.isHidden = !(sidebarShown && hasScopes) }
        }
    }

    func insertSidebarItems() {
        for (index, id) in FindToolbar.sidebarItems.enumerated() { toolbar.insertItem(withItemIdentifier: id, at: index) }
        applyScopes()
    }

    // MARK: Showing

    /// The strip is there while a search is on; its replace controls only after ⌘R.
    private func setActive(_ active: Bool, replace: Bool) {
        let changed = active != isActive
        isActive = active
        replaceVisible = active && replace
        for view in [replaceField, replaceActions] { view.isHidden = !replaceVisible }
        searchItem.isOn = active
        if changed { onShown?(active) }
    }

    /// The toolbar button opens the strip and closes it again; ⌘F only ever opens it.
    @objc private func toggleFind(_ sender: Any?) {
        if isActive { close() } else { show(replace: false) }
    }

    /// ⌘F / ⌘R. A one-line selection becomes the query. (Searching within a selection of several lines is put away for now.)
    func show(replace: Bool) {
        guard !showingDiff || picture == nil else { return }
        let replace = replace && page == nil
        setActive(true, replace: replace || replaceVisible)
        if let text = page?.selectedText ?? editor.selectedText, !text.isEmpty, !text.contains(where: { $0.isNewline }) {
            field.stringValue = text
        }
        if replace && !field.stringValue.isEmpty {
            field.window?.makeFirstResponder(replaceField)
        } else {
            field.window?.makeFirstResponder(field)
            field.selectText(nil)
        }
        push(force: true)
    }

    func close() {
        let window = editor.window
        dismiss()
        window?.makeFirstResponder(target)
    }

    /// Ends the search and hides its controls without moving the focus.
    private func dismiss() {
        target.setSearch(nil)
        pushed = nil
        field.stringValue = ""
        setActive(false, replace: false)
    }

    /// Debug: the strip as it stands — "alpha | 1/2", with what is switched on after it; "off" when it is closed.
    var summary: String {
        guard isActive else { return "off" }
        var parts = [field.stringValue, counter.stringValue]
        if counter.textColor == .notFound { parts.append("red") }
        for option in [SearchOption.matchCase, .words, .regex] where options.isSelected(forSegment: option.rawValue) { parts.append("\(option)") }
        if replaceVisible { parts.append("replace") }
        return parts.joined(separator: " | ")
    }

    func toggle(_ option: SearchOption) {
        if options.caseOnly && option != .matchCase { return }
        option.toggle(in: options)
        push()
    }

    var query: String {
        get { field.stringValue }
        set { field.stringValue = newValue; push() }
    }

    // MARK: Searching

    /// Runs the query when it changed and moves to the nearest match unless the selection already is one.
    private func push(force: Bool = false) {
        let q = SearchOption.query(field.stringValue, from: options)
        guard force || q != pushed else { return }
        pushed = q
        target.setSearch(q)
        if target.currentMatch == nil { target.findNext(backwards: false) }
        updateCounter()
    }

    private func updateCounter() {
        let n = target.matchCount
        let empty = field.stringValue.isEmpty
        if empty {
            counter.stringValue = ""
        } else if !target.searchIsValid {
            counter.stringValue = String(localized: .toolbarBadPattern)
        } else if target.searching {
            counter.stringValue = String(localized: .searchSearching)
        } else if n == 0 {
            counter.stringValue = String(localized: .searchResultsEmpty)
        } else if page is HTMLPreview {
            counter.stringValue = ""
        } else {
            let total = n >= Searcher.limit ? "\(n)+" : "\(n)"
            counter.stringValue = target.currentMatch.map { String(localized: .searchIndex($0 + 1, total)) } ?? String(localized: .searchResults(total))
        }
        let failed = !empty && !target.searching && n == 0
        counter.textColor = failed ? .notFound : .secondaryLabelColor
        field.textColor = failed ? .notFound : .labelColor
        nav.isEnabled = n > 0
        replaceActions.isEnabled = page == nil && n > 0
    }

    @objc private func optionChanged() { push(force: true) }

    @objc private func navigate() { nav.selectedSegment == 0 ? previous() : next() }
    @objc private func replaceAction() { replaceActions.selectedSegment == 0 ? replaceOne() : replaceAll() }

    @objc private func fieldAction() {
        push()
        if NSApp.currentEvent?.type == .keyDown { NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? previous() : next() }
    }

    func next() { push(); target.findNext(backwards: false) }
    func previous() { push(); target.findNext(backwards: true) }
    private func replaceOne() {
        guard page == nil else { return }
        push()
        editor.replaceCurrent(with: replaceField.stringValue)
    }
    private func replaceAll() {
        guard page == nil else { return }
        push()
        editor.replaceAll(with: replaceField.stringValue)
    }

    func controlTextDidChange(_ note: Notification) {
        guard note.object as AnyObject === field else { return }
        push()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) { close(); return true }
        if control === replaceField && selector == #selector(NSResponder.insertNewline(_:)) { replaceOne(); return true }
        return false
    }
}
