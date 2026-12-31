import AppKit

/// One window; each open file is a tab in its toolbar, with an editor of its own.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, NSMenuItemValidation {
    private enum Limits {
        static let recentFolders = 8
        static let menuFiles = 15
        static let welcomeFiles = 12
        static let minimumSidebarWidth: CGFloat = 230
        static let initialSidebarWidth: CGFloat = 310
    }

    private var window: NSWindow!
    private var docs = [Doc]()
    private var current = 0
    private var doc: Doc { docs[current] }
    // The tab on screen, under the names the code had when there was one file:
    private var editor: EditorView { doc.editor }
    private var url: URL? { get { doc.url } set { doc.url = newValue } }
    private var onDisk: Stamp? { get { doc.onDisk } set { doc.onDisk = newValue } }
    private var declined: Stamp? { get { doc.declined } set { doc.declined = newValue } }
    private var committed: Data? { get { doc.committed } set { doc.committed = newValue } }
    private var refused: URL? { get { doc.refused } set { doc.refused = newValue } }
    private var loading: URL? { get { doc.loading } set { doc.loading = newValue } }
    private var loadRequest: Int { get { doc.loadRequest } set { doc.loadRequest = newValue } }
    private var find: FindToolbar?
    private var folder: URL?
    private let history = NavigationHistory()
    private var here: NavigationHistory.Place { .init(url: url, documentID: doc.id, pos: editor.caret) }
    private lazy var choices = ChoiceController()
    private lazy var choicePopover = Popup.Drop(content: choices)
    private var branch: String?
    /// With a folder open the branch stands at the foot of the sidebar, and nowhere else — the bar keeps
    /// it only for a file opened on its own, which has no sidebar to say it.
    private var barBranch: String? { tree != nil ? nil : branch }
    private var gitRequest = 0
    private var sidebarWatch: NSKeyValueObservation?
    private var watcher: Watcher?
    private var watched = [String]()
    private var treeChanged = false
    private var commitHistory: CommitHistory?
    private var reviewHistory: CommitHistory?
    private var review: CommitReview?
    private weak var beforeReview: NSResponder?
    private var tree: FileTreeController?
    private var split: NSSplitViewController?
    private lazy var outline = OutlineController()
    private lazy var outlinePopover: Popup.Drop = {
        let p = Popup.Drop(content: outline)
        outline.onPick = { [weak self] line in
            self?.outlinePopover.close()
            self?.editor.goTo(line: line + 1, column: 1)
            self?.window.makeFirstResponder(self?.editor)
        }
        return p
    }()
    private var root: RootView!
    private let menus = MainMenu()

    /// Runs before NSApplication.run(): the window and its first frame do not wait for the app to finish launching.
    func showWindow() {
        UserDefaults.standard.register(defaults: ["ApplePressAndHoldEnabled": false])   // keys repeat
        NSWindow.allowsAutomaticWindowTabbing = false
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 680),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden   // the tabs name the files
        window.isReleasedWhenClosed = false
        window.delegate = self
        // Not setFrameAutosaveName: it stores the frame without the toolbar's height, and the toolbar is
        // attached only after launch, so the window would come back shorter every time.
        if let saved = UserDefaults.standard.string(forKey: "windowFrame"), NSScreen.screens.contains(where: { $0.frame.intersects(NSRectFromString(saved)) }) {
            window.setFrame(NSRectFromString(saved), display: false)
        } else {
            window.center()
        }
        Trace.mark("window created")
        docs = [Doc()]
        wire(doc)
        Trace.mark("editor view (waits for GPU + atlas)")
        // With no file to show the editor stays hidden from the start, and never asks for a frame the size of the window.
        let file = Boot.takeFile()
        if file == nil { editor.isHidden = true }
        root = RootView(editor: editor)
        root.topInset = max(0, CGFloat(UserDefaults.standard.double(forKey: "toolbarInset")))
        root.keepsStatusRoom = Settings.statusBar
        window.contentView = root
        // The content runs under the title bar, where the toolbar will be. Asked for only now: a window made
        // full-size from the start puts a content view set afterwards over its title bar instead of under it.
        let frame = window.frame
        window.styleMask.insert(.fullSizeContentView)
        window.setFrame(frame, display: false)
        raiseTitleBar()
        window.minSize = NSSize(width: 560, height: 240)
        if let file {
            url = file.url
            onDisk = file.stamp
            doc.encoding = file.encoding
            editor.load(file.buffer, language: file.language, partial: file.rest != nil, prepared: file.tree)
            editor.readOnly = !file.exact
            if let rest = file.rest { loadRest(of: file.url, rest) } else { comeBack(to: file.url) }
        }
        // The other tabs of the last session come back unread: each is read when first shown.
        if Boot.restored != nil, let paths = State.shared.tabs {
            let first = doc
            var all = [Doc]()
            for path in paths where FileManager.default.fileExists(atPath: path) {
                if path == first.url?.path { all.append(first); continue }
                let d = Doc()
                d.url = URL(fileURLWithPath: path)
                d.unread = true
                wire(d)
                all.append(d)
            }
            if !all.contains(where: { $0 === first }) { all.insert(first, at: 0) }
            docs = all
            current = all.firstIndex { $0 === first } ?? 0
        }
        updateTitle()
        window.makeFirstResponder(editor)
        Trace.mark("window configured")
        window.makeKeyAndOrderFront(nil)
        Trace.mark("window ordered front")
        editor.drawFrame()
        CATransaction.flush()
        Trace.mark("first frame presented")
        if Trace.mode == "exit" { exit(0) }
        debugHooks()
    }

    /// Debug, all driven by the environment and ending in exit(): MODEST_SNAPSHOT=<png> writes the editor
    /// frame and <png>.window.png (the window chrome drawn offscreen); MODEST_DUMP=<file> writes the text and
    /// the caret. Before that, in order: MODEST_TYPE=<text> types it, MODEST_DO=<a,b,…> runs commands by name
    /// ("key:alt+shift+down" sends a key press, "type:abc" types, "goto:12:3" jumps), MODEST_FIND=<query> starts a search,
    /// MODEST_SETTINGS=<png> opens the settings window (MODEST_SETTINGS_ROW picks the section) and draws it.
    private func debugHooks() {
        let env = ProcessInfo.processInfo.environment
        guard env["MODEST_SNAPSHOT"] != nil || env["MODEST_DUMP"] != nil || env["MODEST_SETTINGS"] != nil || env["MODEST_ABOUT"] != nil || env["MODEST_ICONS"] != nil else { return }
        @MainActor func write(_ view: NSView?, _ to: String) {
            guard let view, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: to))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
            if let text = env["MODEST_TYPE"] { editor.insertText(text.replacingOccurrences(of: "\\n", with: "\n"), replacementRange: NSRange()) }
            var steps = (env["MODEST_DO"] ?? "").split(separator: ",").map(String.init)[...]
            /// Runs the steps in order; a wait hands the main queue back, so what the app was waiting for can happen.
            @MainActor func proceed() {
                while let step = steps.popFirst() {
                    if step == "barrier", let dump = env["MODEST_DUMP"] {
                        // Let a second process reach the same edit before either one saves.
                        FileManager.default.createFile(atPath: dump + ".ready", contents: nil)
                        let deadline = ProcessInfo.processInfo.systemUptime + 12
                        @MainActor func resume() {
                            if FileManager.default.fileExists(atPath: dump + ".go") { proceed(); return }
                            if ProcessInfo.processInfo.systemUptime > deadline { exit(2) }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { resume() }
                        }
                        resume()
                        return
                    }
                    if step == "expect:loading" {
                        guard loading != nil else { exit(2) }
                        continue
                    }
                    if step == "wait:loaded" || step == "wait:sort" || step == "wait:db" || step == "wait:font" || step == "wait:html" || step == "wait:branch" || step == "wait:history" || step == "wait:patch" || step == "wait:comparison" || step == "wait:pictureinfo" || step == "wait:split" {
                        let deadline = ProcessInfo.processInfo.systemUptime + 5
                        @MainActor func resume() {
                            let ready = switch step {
                            case "wait:loaded": self.loading == nil
                            case "wait:sort": self.sheet?.sorting == false
                            case "wait:db": self.databaseView?.ready == true
                            case "wait:font": self.fontPreview?.loading == false
                            case "wait:html": self.html?.ready == true
                            case "wait:branch": self.tree?.branch != nil
                            case "wait:history": self.commitHistory?.loading == false
                            case "wait:split": self.review?.split != nil
                            case "wait:pictureinfo": self.find?.pictureInfoShown == true
                            case "wait:comparison": self.review?.imageBar?.canvas.delta != nil
                            default: self.review?.loaded == true
                            }
                            if ready { proceed(); return }
                            if ProcessInfo.processInfo.systemUptime > deadline { exit(2) }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { resume() }
                        }
                        resume()
                        return
                    }
                    if step.hasPrefix("wait:") {
                        DispatchQueue.main.asyncAfter(deadline: .now() + (Double(step.dropFirst(5)) ?? 0) / 1000) { proceed() }
                        return
                    }
                    run(step)
                }
                finish()
            }
            @MainActor func run(_ step: String) {
                if step.hasPrefix("key:"), let s = Shortcut(String(step.dropFirst(4))),
                   let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: s.modifiers, timestamp: 0, windowNumber: window.windowNumber,
                                                context: nil, characters: s.key, charactersIgnoringModifiers: s.key, isARepeat: false,
                                                keyCode: ["up": 126, "down": 125, "left": 123, "right": 124, "return": 36][step.split(separator: "+").last.map(String.init) ?? ""] ?? 0) {
                    editor.keyDown(with: event)
                } else if step.hasPrefix("menukey:"), let s = Shortcut(String(step.dropFirst(8))) {
                    // As a real press goes: the menu's key equivalents first, then the view the keyboard is in. The
                    // event is made the way the keyboard makes it — Shift already applied to punctuation.
                    let codes: [String: UInt16] = ["[": 33, "]": 30, "/": 44, "-": 27, "=": 24, "z": 6, "left": 123, "right": 124, "backspace": 51, "delete": 117]
                    let shifted = ["[": "{", "]": "}", "/": "?", "-": "_", "=": "+"]
                    let name = step.split(separator: "+").last.map(String.init) ?? ""
                    let typed = s.modifiers.contains(.shift) ? shifted[name] ?? s.key : s.key
                    if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: s.modifiers, timestamp: 0, windowNumber: window.windowNumber,
                                                    context: nil, characters: typed, charactersIgnoringModifiers: typed, isARepeat: false, keyCode: codes[name] ?? 0),
                       NSApp.mainMenu?.performKeyEquivalent(with: event) != true {
                        window.firstResponder?.keyDown(with: event)
                    }
                } else if step.hasPrefix("pick:") {   // "pick:9:255:0:128:0.5" — a colour picked for the square on line 9
                    let n = step.dropFirst(5).split(separator: ":").compactMap { Double($0) }
                    if n.count == 5 { editor.debugPick(line: Int(n[0]) - 1, red: n[1] / 255, green: n[2] / 255, blue: n[3] / 255, alpha: n[4]) }
                } else if step == "autosave" {   // as leaving the app does
                    autosaveAll()
                } else if step.hasPrefix("peek:") {   // "peek:9" is a click on the change mark of line 9; "peek:rollback", "peek:next"… its actions
                    let what = String(step.dropFirst(5))
                    if let line = Int(what) { editor.showChange(at: line - 1) } else { editor.debugPeek(what) }
                } else if step.hasPrefix("tabright:") {   // a right click on that tab, as an event
                    find?.tabs.debugRightClick((Int(step.dropFirst(9)) ?? 1) - 1)
                } else if step.hasPrefix("tabmenu:") {   // "tabmenu:2" lists the menu of the second tab, "tabmenu:2:Close All Tabs" picks from it
                    let parts = step.dropFirst(8).split(separator: ":", maxSplits: 1).map(String.init)
                    let listed = find?.tabs.debugMenu((Int(parts[0]) ?? 1) - 1, choose: parts.count > 1 ? parts[1] : nil) ?? ""
                    FileHandle.standardError.write("tabmenu \(parts[0]): \(listed)\n".data(using: .utf8)!)
                } else if step == "commits" {
                    tree?.pressHistory()
                } else if step.hasPrefix("commits:") {
                    commitHistory?.debug(String(step.dropFirst(8)))
                } else if step.hasPrefix("review:") {
                    review?.debug(String(step.dropFirst(7)))
                } else if step.hasPrefix("gotofile:") || step.hasPrefix("findinfiles:") {   // the search panel opened and this typed in it
                    let files = step.hasPrefix("gotofile:")
                    showProjectSearch(files ? .files : .text)
                    projectSearch.debugType(String(step.dropFirst(files ? 9 : 12)))
                } else if step == "searchbutton" {   // the magnifier beside the folder's name
                    searchInFolder(nil)
                } else if step.hasPrefix("searchmask:") {
                    projectSearch.debugMask(String(step.dropFirst(11)))
                } else if step.hasPrefix("searchopt:") {   // "searchopt:0" Match Case, 1 Words, 2 Regex
                    if let option = SearchOption(rawValue: Int(step.dropFirst(10)) ?? 0) { projectSearch.toggle(option) }
                } else if step.hasPrefix("searchkey:") {   // down, up, tab, esc, enter — as typed in its field
                    projectSearch.debugKey(String(step.dropFirst(10)))
                } else if step.hasPrefix("tabtype:") {   // "tabtype:2=a/b" types into the second tab's name field, a key at a time, and leaves it open
                    let parts = step.dropFirst(8).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                    find?.tabs.debugType((Int(parts[0]) ?? 1) - 1, parts.count > 1 ? parts[1] : "")
                } else if step.hasPrefix("tabrename:") {   // "tabrename:2=New.kt" types a name into the second tab's field; "tabrename:2" presses Esc in it
                    let parts = step.dropFirst(10).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                    find?.tabs.debugRename((Int(parts[0]) ?? 1) - 1, to: parts.count > 1 ? parts[1] : nil)
                } else if step.hasPrefix("carets:") {
                    editor.debugCarets(String(step.dropFirst(7)))
                } else if step == "esc" {
                    editor.cancelOperation(nil)
                } else if step.hasPrefix("welcome:") {   // a click on the n-th line of the empty screen's lists, folders first; "welcome:new" its New File
                    let what = step.dropFirst(8)
                    if let n = Int(what) { (root.notice as? WelcomeView)?.debugClick(n) } else if what == "new" { (root.notice as? WelcomeView)?.debugPress(String(localized: .menuNewFile)) }
                } else if step.hasPrefix("press:") {   // a key put in the event queue, as the keyboard does: event monitors see it too. "press:escape", "press:a"
                    let keys: [String: (UInt16, Int)] = ["escape": (53, 0x1B), "return": (36, 0x0D), "backspace": (51, 0x7F),
                                                         "down": (125, NSDownArrowFunctionKey), "up": (126, NSUpArrowFunctionKey)]
                    let name = String(step.dropFirst(6))
                    let (code, char) = keys[name] ?? (0, Int(name.unicodeScalars.first?.value ?? 97))
                    let typed = String(UnicodeScalar(UInt32(char)).map(Character.init) ?? "a")
                    if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: window.windowNumber, context: nil, characters: typed,
                                                    charactersIgnoringModifiers: typed, isARepeat: false, keyCode: code) {
                        NSApp.postEvent(event, atStart: false)
                    }
                } else if step.hasPrefix("do:") {   // a key's command by name, as the input system sends it: "do:moveRight:"
                    editor.doCommand(by: NSSelectorFromString(String(step.dropFirst(3))))
                } else if step.hasPrefix("type:") {
                    let target = root.review == nil ? editor : review?.diff
                    target?.insertText(String(step.dropFirst(5)), replacementRange: NSRange())
                } else if step.hasPrefix("findtype:") {   // typed into the find strip's field, which is open
                    find?.query = String(step.dropFirst(9))
                } else if step == "checkdisk" {
                    checkDisk()
                } else if step == "profile" {
                    Trace.sample(editor, open: url != nil)
                } else if step.hasPrefix("bench") {
                    editor.benchmark(String(step.dropFirst(5)))
                } else if step.hasPrefix("goto:") {
                    let n = step.dropFirst(5).split(separator: ":").compactMap { Int($0) }
                    editor.goTo(line: n.first ?? 1, column: n.count > 1 ? n[1] : 1)
                } else if step.hasPrefix("decl:") || step.hasPrefix("hover:") {
                    let n = step.split(separator: ":").dropFirst().compactMap { Int($0) }
                    guard n.count == 2 else { return }
                    if step.hasPrefix("hover:") { editor.debugHover(line: n[0], column: n[1]); return }
                    editor.goTo(line: n[0], column: n[1])
                    editor.goToDeclaration(nil)
                } else if step == "about" {
                    showAbout(nil)
                } else if step.hasPrefix("choice:") {
                    choices.pick(row: (Int(step.dropFirst(7)) ?? 1) - 1)
                } else if step.hasPrefix("outline:") {
                    showOutline(nil)
                    if let row = Int(step.dropFirst(8)) { outline.pick(row: row) }
                } else if step.hasPrefix("click:") {
                    editor.debugClick(Int(step.dropFirst(6)) ?? 1)
                } else if step.hasPrefix("deletion:") {
                    editor.debugClick(Int(step.dropFirst(9)) ?? 1, deletion: true)
                } else if step.hasPrefix("open:") {
                    open(URL(fileURLWithPath: String(step.dropFirst(5))))
                } else if step.hasPrefix("preview:") {
                    open(URL(fileURLWithPath: String(step.dropFirst(8))), preview: true)
                } else if step.hasPrefix("tabhover:") {   // the pointer over that tab
                    find?.tabs.debugHover((Int(step.dropFirst(9)) ?? 1) - 1)
                } else if step.hasPrefix("tab:") {
                    selectTab((Int(step.dropFirst(4)) ?? 1) - 1)
                } else if step.hasPrefix("toolbarclick:") {   // the mouse pressed on the toolbar button with that tooltip ("toolbarclick:Scopes"); its menu opens and stays
                    let tip = String(step.dropFirst(13))
                    @MainActor func find(_ v: NSView) -> NSView? {
                        if v.toolTip == tip { return v }
                        for s in v.subviews { if let f = find(s) { return f } }
                        return nil
                    }
                    if let frame = window.contentView?.superview, let target = find(frame) {
                        let at = target.convert(NSPoint(x: target.bounds.midX - 6, y: target.bounds.midY), to: nil)
                        FileHandle.standardError.write("toolbarclick \(type(of: target)) at \(at)\n".data(using: .utf8)!)
                        DispatchQueue.main.async {
                            for type in [NSEvent.EventType.leftMouseDown] {   // pressed and held: a menu opens and stays, for a picture
                                if let e = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                              windowNumber: self.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                                    NSApp.postEvent(e, atStart: false)
                                }
                            }
                        }
                    } else {
                        FileHandle.standardError.write("toolbarclick: no view with tooltip \(tip)\n".data(using: .utf8)!)
                    }
                } else if step.hasPrefix("reopen:") || step.hasPrefix("convert:") {   // "reopen:windows-1251", "convert:UTF-8": the File menu's encoding lists
                    let reopen = step.hasPrefix("reopen:"), name = String(step.drop { $0 != ":" }.dropFirst())
                    if let i = FileEncoding.offered.firstIndex(where: { $0.name == name }) {
                        let item = NSMenuItem()
                        item.representedObject = i
                        if reopen { reopenEncoding(item) } else { convertEncoding(item) }
                    }
                } else if step == "scope" {   // Add to / Remove from Scopes, as the right click on the folder's name offers
                    toggleScope(nil)
                } else if step.hasPrefix("scopepick:"), let n = Int(step.dropFirst(10)), let menu = find?.scopesMenu {   // the n-th scope in the menu
                    menu.update()
                    let picks = menu.items.filter { $0.action == #selector(openScope(_:)) }
                    if picks.indices.contains(n - 1), picks[n - 1].isEnabled {
                        menu.performActionForItem(at: menu.index(of: picks[n - 1]))
                    }
                } else if step.hasPrefix("sidebarwidth:"), let w = Double(step.dropFirst(13)) {   // the divider dragged to that width
                    split?.splitView.setPosition(w, ofDividerAt: 0)
                } else if step == "folderup" {
                    showEnclosingFolder(nil)
                } else if step.hasPrefix("toolbarpress:") {   // "toolbarpress:render": that button's own press, without the mouse
                    if step.dropFirst(13).hasPrefix("model") { find?.pressModel(String(step.dropFirst(18))); return }
                    if step.dropFirst(13).hasPrefix("picture") { find?.pressPicture(String(step.dropFirst(13))) }   // (the picture's three are one item)
                    (window.toolbar?.items.first { $0.itemIdentifier.rawValue == String(step.dropFirst(13)) } as? DiscItem)?.press()
                } else if step.hasPrefix("cell:") {   // "cell:2:3:text": the table's row 2, column 3 becomes that
                    let p = step.dropFirst(5).split(separator: ":", maxSplits: 2).map(String.init)
                    if p.count == 3, let r = Int(p[0]), let c = Int(p[1]) { sheet?.set(row: r - 1, column: c - 1, to: p[2]) }
                } else if step.hasPrefix("tableformat:") || step.hasPrefix("htmloption:") {
                    let name = String(step.drop(while: { $0 != ":" }).dropFirst())
                    let item = step.hasPrefix("htmloption:") ? find?.htmlOptionsItem : find?.tableFormatItem
                    if let menu = item?.onMenu?(), let index = menu.items.firstIndex(where: { $0.identifier?.rawValue == name }) {
                        menu.performActionForItem(at: index)
                    }
                } else if step.hasPrefix("tablesort:") {   // a click on that column's header (0: the line numbers)
                    let parts = step.split(separator: ":")
                    guard parts.count > 1, let column = Int(parts[1]), let sheet else { return }
                    if column == 0 { sheet.unsorted() }
                    else if (1...sheet.columns).contains(column) { sheet.sort(column: column - 1, extending: parts.last == "+") }
                } else if step.hasPrefix("font:") {
                    let key = String(step.dropFirst(5))
                    if key == "end" { fontPreview?.moveToEndOfDocument(nil); return }
                    if key.hasPrefix("sample:"), let field = root.noticeField, window.makeFirstResponder(field),
                       let input = field.currentEditor() as? NSTextView {
                        input.selectAll(nil)
                        let text = String(key.dropFirst(7))
                        if text.isEmpty { input.deleteBackward(nil) } else { input.insertText(text, replacementRange: input.selectedRange()) }
                        return
                    }
                    if let item = window.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == "fontPreview" }) as? DiscItem,
                       let menu = item.onMenu?() {
                        for sub in [menu] + menu.items.compactMap(\.submenu) {
                            if let i = sub.items.firstIndex(where: { $0.identifier?.rawValue == key }) { sub.performActionForItem(at: i); break }
                        }
                    }
                } else if step.hasPrefix("model:") { model?.debug(String(step.dropFirst(6)))
                } else if step.hasPrefix("db:") { databaseView?.debug(String(step.dropFirst(3)))
                } else if step.hasPrefix("picture:") { picture?.debug(String(step.dropFirst(8)))   // "picture:in", "out", "actual", "fit", "chess", "grid", "zoom:800", "pan:40:0"
                } else if step.hasPrefix("pageline:") { page?.canvas.debugScroll(toLine: (Int(step.dropFirst(9)) ?? 1) - 1)   // the page scrolled to what that line of the file became
                } else if step.hasPrefix("pageselect:") {   // "pageselect:2:0:4:9": from row 2's first character to row 4's tenth; "pageselect:all"
                    let p = step.dropFirst(11).split(separator: ":").compactMap { Int($0) }
                    if p.count == 4 { page?.canvas.debugSelect((p[0] - 1, p[1]), (p[2] - 1, p[3])) } else { page?.canvas.selectAll(nil) }
                } else if step.hasPrefix("pagelink:") { page?.canvas.debugFollow((Int(step.dropFirst(9)) ?? 1) - 1)        // the n-th link of the page followed
                } else if step.hasPrefix("tablebar:") { sheet?.canvas.debugDragBar(to: (Double(step.dropFirst(9)) ?? 50) / 100)   // "tablebar:50": the scroll bar dragged to the track's middle
                } else if step.hasPrefix("tablescroll:") { sheet?.canvas.scroll(toRow: (Int(step.dropFirst(12)) ?? 1) - 1)
                } else if step.hasPrefix("tablecol:") {   // "tablecol:insert:2", "delete:2", "hide:2", "show", "rename:2:name", "header:off"
                    let p = step.dropFirst(9).split(separator: ":", maxSplits: 2).map(String.init), c = (p.count > 1 ? Int(p[1]) ?? 1 : 1) - 1
                    switch p.first {
                    case "insert": sheet?.insertColumn(at: c)
                    case "delete": sheet?.deleteColumn(c)
                    case "hide": sheet?.hide(column: c)
                    case "show": sheet?.showAllColumns()
                    case "rename": sheet?.rename(column: c); if p.count > 2 { (window.firstResponder as? NSText)?.string = p[2]; sheet?.endEditing(commit: true) }
                    case "header": sheet?.setHeader(p.count > 1 && p[1] == "on")
                    default: break
                    }
                } else if step.hasPrefix("celledit:") {
                    let p = step.dropFirst(9).split(separator: ":").compactMap { Int($0) }
                    if p.count == 2 { sheet?.edit(Sheet.Cell(row: p[0] - 1, column: p[1] - 1)) }
                } else if step.hasPrefix("cellgo:") {   // "cellgo:2:3" puts the cursor there, "cellgo:2:3:+" extends the choice to it
                    let p = step.dropFirst(7).split(separator: ":").map(String.init)
                    if p.count >= 2, let r = Int(p[0]), let c = Int(p[1]) { sheet?.select(Sheet.Cell(row: r - 1, column: c - 1), extending: p.count > 2) }
                } else if step == "tablecopy" { sheet?.copy()
                } else if step == "tableclear" { sheet?.clear()
                } else if step.hasPrefix("tablerow:") {   // "tablerow:add:2", "tablerow:del:2"
                    let p = step.dropFirst(9).split(separator: ":").map(String.init)
                    if p.count >= 2, let r = Int(p[1]) {
                        switch p[0] {
                        case "add": sheet?.add(below: true, row: r - 1)
                        case "ask": sheet?.selectRows((r - 1)...(p.count > 2 ? (Int(p[2]) ?? r) - 1 : r - 1)); sheet?.deleteChosen()   // the question the keys ask; only a real window shows it
                        case "dup": sheet?.select(Sheet.Cell(row: r - 1, column: 0)); sheet?.duplicate()
                        case "up", "down": sheet?.select(Sheet.Cell(row: r - 1, column: 0)); sheet?.moveRows(p[0] == "up" ? -1 : 1)
                        default: sheet?.delete(rows: [r - 1])
                        }
                    }
                } else if step.hasPrefix("runpick:") {   // the n-th line of the Run pull-down
                    self.run(target: (Int(step.dropFirst(8)) ?? 1) - 1)
                } else if step == "folderback" {
                    showFolderBack(nil)
                } else if step == "closetab" {
                    closeTab(nil)
                } else if step.hasPrefix("fold:") {
                    editor.debugFold(Int(step.dropFirst(5)) ?? 1)
                } else if step.hasPrefix("glide:") {   // "glide:120:-3": that many trackpad scroll steps of that many points, unevenly spaced
                    let n = step.dropFirst(6).split(separator: ":").compactMap { Double($0) }
                    if n.count == 2 { editor.debugGlide(count: Int(n[0]), dy: CGFloat(n[1])) }
                } else if step.hasPrefix("scroll:") {
                    editor.debugScroll(toLine: Int(step.dropFirst(7)) ?? 1)
                } else if step.hasPrefix("treedo:") {
                    tree?.debug(String(step.dropFirst(7)))
                } else if step.hasPrefix("tree:") {
                    tree?.activate(path: String(step.dropFirst(5)))
                } else if let command = Command(rawValue: step) {
                    NSApp.sendAction(command.selector, to: editor.responds(to: command.selector) ? editor : nil, from: nil)
                }
            }
            @MainActor func finish() {
            if let query = env["MODEST_FIND"] {
                find?.show(replace: env["MODEST_REPLACE"] != nil)
                find?.query = query
            }
            finishSearch(replace: env["MODEST_REPLACE"] == "all")
            }
            @MainActor func finishSearch(replace: Bool) {
            if editor.searching || previewFindTarget?.searching == true || (env["MODEST_DUMP"] != nil && projectSearch.isSearchingText) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { finishSearch(replace: replace) }
                return
            }
            if replace && previewFindTarget == nil { editor.replaceAll(with: "REPLACED"); finishSearch(replace: false); return }
            if env["MODEST_SETTINGS"] != nil {
                showSettings(nil)
                if let row = env["MODEST_SETTINGS_ROW"].flatMap({ Int($0) }) { SettingsWindowController.shared.selectRow(row) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
                if let path = env["MODEST_SNAPSHOT"] {
                    if let image = editor.snapshot() {
                        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    }
                    write(window.contentView?.superview, path + ".window.png")
                    write(tree?.worktreesForSnapshot, path + ".worktrees.png")
                    if let history = commitHistory { write(history.contentForSnapshot, path + ".history.png") }
                    if let info = review?.infoContent { write(info.view.window?.contentView, path + ".commit.png") }
                    if let panes = review?.split {
                        for (side, view) in [("before", panes.left), ("after", panes.right)] {
                            if let image = view.snapshot() {
                                try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path + ".diff." + side + ".png"))
                            }
                        }
                    } else if let image = review?.image?.snapshot() ?? review?.diff.snapshot() {
                        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path + ".diff.png"))
                    }
                    if let image = page?.canvas.snapshot() {   // the page a Markdown file is shown as
                        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path + ".page.png"))
                    }
                    if let image = fontPreview?.snapshot() {
                        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path + ".font.png"))
                    }
                    if let image = model?.snapshot() {
                        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path + ".model.png"))
                    }
                    if let image = picture?.snapshot() {   // a picture file, as it is shown
                        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path + ".picture.png"))
                    }
                    if let image = (sheet?.canvas ?? databaseView?.canvas)?.snapshot() {   // the table a CSV file is shown as: the same renderer, its own layer
                        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path + ".table.png"))
                    }
                    if projectSearch.isShown {
                        write(projectSearch.contentForSnapshot, path + ".search.png")
                        if let image = projectSearch.previewForSnapshot?.snapshot() {
                            try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path + ".preview.png"))
                        }
                    }
                }
                if let path = env["MODEST_DUMP"] {
                    let languageName: String
                    switch editor.highlighter.language {
                    case .plain: languageName = "plain"
                    case .markdown: languageName = "markdown"
                    case .light(let code): languageName = code.rawValue + "-light"
                    case .lexical(let dialect): languageName = dialect.rawValue + "-light"
                    case .code(let code): languageName = code.rawValue
                    }
                    let text = String(decoding: editor.buffer.data(), as: UTF8.self) + "\n@caret \(editor.caret.line + 1):\(editor.caret.col + 1) selection \(editor.selectedText ?? "")\n@carets \(editor.caretSummary)\n@changes \(editor.changeSummary)\n@errors \(editor.errorSummary)\n@folds \(editor.foldSummary)\n@language \(languageName)\n@link \(editor.linkSummary)\n@colors \(editor.swatchSummary)\n@find \(find?.summary ?? "off")\n@guide \(editor.guideSummary)\n@pair \(editor.pairSummary)\n@peek \(editor.peekSummary)\n@table \(sheet?.summary ?? "off")\n@html \(html.map { $0.ready ? ($0.title ?? "ready") : "loading" } ?? "off")\n@page \(page?.summary ?? "off")\n@model \(model?.summary ?? "off")\n@picture \(picture?.summary ?? "off")\(picture.map { "\n@info " + (find?.pictureInfoShown == true ? "shown " : "") + PictureInfo.summary(PictureInfo.read($0.url)) } ?? "")\n@render \(find?.renderItem.isHidden == false ? "button" : "no button")\n@run \(runCommand.map { "[" + $0 + "]" } ?? "no")\(find?.runItem.isHidden == false ? " button" : "")\(runTargets.isEmpty ? "" : " targets: " + runTargets.map { $0.name + " = " + $0.command }.joined(separator: " | "))\(ran.map { " ran in " + $0 } ?? "")\n" + ((root.notice as? VacantView).map { "@vacant \($0.text)\n" } ?? "") + ((root.notice as? WelcomeView).map { "@welcome \($0.summary)\n" } ?? "") + ((root.notice as? NoticeView).map { "@notice \($0.url.lastPathComponent): \($0.reason)\n" } ?? "")
                    var menu = "@font \(fontPreview?.summary ?? "off")\n"
                    if let databaseView { menu += "@database \(databaseView.summary)\n" }
                    for item in NSApp.mainMenu?.item(withTitle: String(localized: .menuFile))?.submenu?.items ?? [] where !item.isSeparatorItem {
                        let s = Shortcut.display(key: item.keyEquivalent, modifiers: item.keyEquivalentModifierMask)
                        menu += "@menu File > \(item.title) \(item.keyEquivalent.isEmpty ? "" : s)\n"
                    }
                    menu += "@title \(window.title) | \(find?.tabs.status?.string ?? "")\n@tabs \(find?.tabs.summary ?? "")\n"
                    if let bar = root.status { menu += "@status \(bar.summary)\n" }
                    if let move = root.move { menu += "@move \(move.inferred ? "possible" : "confirmed") \(move.from) -> \(move.to)\n@moveLabel \(root.moveLabel.stringValue)\n" }
                    menu += "@subtitle \(window.subtitle)\n@encoding \(doc.encoding.name)\(editor.readOnly ? " read-only" : "")\n"
                    if choicePopover.isShown { for row in choices.rows { menu += "@choice \(row)\n" } }
                    for line in Popup.Question.asked { menu += "@asked \(line)\n" }
                    if let tree { menu += "@folder \(tree.headingText)\n" }
                    if let tree, let button = window.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == "scopes" }) as? NSMenuToolbarItem {
                        let scopesMenu = button.menu
                        tree.headMenu.update()   // validated, as a right click shows it
                        menu += "@scopes [\(tree.headMenu.items.first?.title ?? "")]\(button.isHidden ? " (button hidden)" : "") " + scopesMenu.items.dropFirst().map { $0.isSeparatorItem ? "—" : ($0.state == .on ? "✓" : "") + $0.title }.joined(separator: " | ") + "\n"
                    }
                    if let button = window.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == "treeOptions" }) as? NSMenuToolbarItem {
                        button.menu.update()
                        menu += "@treeOptions " + button.menu.items.map { $0.isSeparatorItem ? "—" : ($0.state == .on ? "✓" : "") + $0.title }.joined(separator: " | ") + "\n"
                    }
                    if let tree { menu += "@treehead \(tree.headingText)\(tree.backTarget.map { "  back: " + $0.lastPathComponent } ?? "")\(tree.dimmedButtons.isEmpty ? "" : "  dimmed: " + tree.dimmedButtons)\n" }
                    if let tree {
                        menu += "@gitfilter \(tree.filterSummary)\n"
                        menu += "@island \(tree.islandGeometry)\n"
                        menu += "@reference \(tree.referenceText)\n"
                        @MainActor func edges(_ view: NSView?) -> String {
                            guard let view, !view.isHidden else { return "off" }
                            let frame = view.convert(view.bounds, to: nil)
                            return "\(frame.minY)…\(frame.maxY)"
                        }
                        let right: NSView? = root.review == nil ? root.status : review?.bottom
                        menu += "@bars \(edges(tree.footerForSnapshot)) | \(edges(right))\n"
                    }
                    for line in commitHistory?.summary ?? [] { menu += "@commits \(line)\n" }
                    if let review {
                        if let panes = review.split {
                            for (name, view) in [("before", panes.left), ("after", panes.right)] {
                                menu += "@pane \(name) top \(view.place.top + 1) selected \(view.selectedText ?? "")\n"
                                for line in view.buffer.lines.prefix(20) { menu += "@\(name) \(String(decoding: line, as: UTF16.self))\n" }
                            }
                        }
                        if let find, find.pictureToolsVisible {
                            menu += "@picturetools visible\n"
                            if find.pictureInfoShown { menu += "@reviewinfo \(find.infoSummary)\n" }
                        }
                        if let bar = review.imageBar { menu += "@imagediff \(bar.summary)\n" }
                        menu += "@commitnav \(review.navigationSummary)\n"
                        menu += "@caption \(review.caption.stringValue)\n"
                        for line in (review.caption.toolTip ?? "").components(separatedBy: "\n") { menu += "@captiontip \(line)\n" }
                        if let info = review.infoContent {
                            for line in info.text.string.components(separatedBy: "\n") { menu += "@commitinfo \(line)\n" }
                        }
                        for line in review.summary { menu += "@review \(line)\n" }
                    }
                    if let query = tree?.visibleSearch { menu += "@treesearch \(query)\n" }
                    for row in tree?.visibleRows ?? [] { menu += "@tree \(row)\n" }
                    if let tree, !tree.cutShortRows.isEmpty { menu += "@cutshort \(tree.cutShortRows.joined(separator: " | "))\n" }
                    if let tabs = find?.tabs, !tabs.tabs.isEmpty { menu += "@tabtips \(tabs.tipSummary)\n" }
                    if let field = find?.tabs.renameSummary { menu += "@tabrename \(field)\n" }
                    if projectSearch.isShown { for line in projectSearch.summary { menu += "@search \(line)\n" } }
                    if let tree { menu += "@frames sidebar \(tree.view.frame) root \(root.frame) editor \(editor.frame) window \(window.frame.size)\n" }
                    try? (text + menu).write(toFile: path, atomically: true, encoding: .utf8)
                    if let side = env["MODEST_SIDEBAR"] { write(tree?.outlineForSnapshot, side) }
                    if outlinePopover.isShown || env["MODEST_OUTLINE"] != nil {
                        for row in outline.rows { menu += "@outline \(row)\n" }
                        try? (text + menu).write(toFile: path, atomically: true, encoding: .utf8)
                        if let png = env["MODEST_OUTLINE"] { write(outline.tableForSnapshot, png) }
                    }
                    if let split { menu += "@sidebar collapsed \(split.splitViewItems[0].isCollapsed)\n"; try? (text + menu).write(toFile: path, atomically: true, encoding: .utf8) }
                }
                if let path = env["MODEST_SETTINGS"] { write(SettingsWindowController.shared.window?.contentView?.superview, path) }
                if let path = env["MODEST_ICONS"], let tiff = FileIcon.sheet().tiffRepresentation {   // the tree's file icons, all of them
                    try? NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                }
                if let path = env["MODEST_ABOUT"] {   // after an "about" step: the panel, drawn offscreen
                    write(aboutPanel?.contentView?.superview, path)
                }
                remember()
                if env["MODEST_HOLD"] == nil { State.flush(); exit(0) }   // held open: something outside wants to look at the real window
            }
            }
            proceed()
        }
    }

    private func wire(_ d: Doc) {
        d.editor.onSuspend = { [weak d] in d?.committed = nil }
        d.editor.onComparison = { [weak self, weak d] in
            guard let self, d === self.doc else { return }
            self.root.updateMoveLabel()
        }
        d.editor.onCancel = { [weak self] in
            if self?.find?.isActive == true { self?.find?.close() }
            else if self?.review != nil { self?.endReview() }
        }
        d.editor.onChange = { [weak self, weak d] in
            guard let self, let d else { return }
            if d.htmlOptions.javaScript { d.htmlOptions.javaScript = false }
            if d.editor.isDirty { d.preview = false; self.idleSave.schedule() }   // an edited file keeps its tab
            if d === self.doc, self.sheet?.editor === d.editor { self.sheet?.changed() }
            if d === self.doc, self.page?.editor === d.editor { self.page?.changed() }
            if d === self.doc, self.model != nil || self.html != nil, d.refused == nil { self.showSheet() }
            if d === self.doc, self.sheet?.editor === d.editor || self.page?.editor === d.editor { _ = self.textIsShown() }
            if d === self.doc { self.window.isDocumentEdited = d.editor.isDirty; self.updateStatus() }   // (the lines counted there)
            // Every keystroke comes here; the tabs change only when the file turns dirty, clean or permanent.
            if let i = self.docs.firstIndex(where: { $0 === d }), let shown = self.find?.tabs.tabs, i < shown.count,
               shown[i].dirty == self.unsaved(d), shown[i].preview == d.preview { return }
            self.updateTabs()
        }
        d.editor.navigationPlace = { [weak self, weak d] in (d?.url, self?.folder) }
        d.editor.contextMenu = { [weak self] in self?.editorMenu() }
        d.editor.onNavigate = { [weak self, weak d] target in
            if let d { self?.follow(target, from: d) }
        }
        d.editor.onChoose = { [weak self, weak d] result, rect in
            if let d { self?.choose(result, by: rect, from: d) }
        }
        d.editor.onJump = { [weak self, weak d] pos in
            if let d, d === self?.doc { self?.history.note(.init(url: d.url, documentID: d.id, pos: pos)) }
        }
        d.editor.onErrorStatus = { [weak self, weak d] in
            if d === self?.doc { self?.updateTitle() }
        }
        d.editor.onCaret = { [weak self, weak d] in
            if let d, d === self?.doc, let sheet = self?.sheet, sheet.editor === d.editor { sheet.follow(d.editor.caret) }
            if let d, d === self?.doc, let page = self?.page, page.editor === d.editor { page.reveal(line: d.editor.caret.line) }
            if d === self?.doc { self?.updateStatus() }
        }
    }

    /// Puts the title bar's view back over the content. AppKit leaves it underneath when the content view is
    /// set on a window before its first display, and the editor would then draw over the title and the toolbar.
    private func raiseTitleBar() {
        guard let frame = window.contentView?.superview,
              let bar = frame.subviews.first(where: { String(describing: type(of: $0)).contains("TitlebarContainer") }),
              frame.subviews.last !== bar else { return }
        frame.addSubview(bar, positioned: .above, relativeTo: nil)
    }

    // MARK: Find

    /// The toolbar makes the title bar taller; the inset the editor had until now is given back, so the
    /// text does not move. The measured difference is remembered for the next launch.
    private func attachToolbar() {
        let find = FindToolbar(editor: editor)
        self.find = find
        find.showPage(previewFindTarget)
        find.scopesMenu.delegate = self
        refreshScopes()
        find.tabs.onSelect = { [weak self] in self?.selectTab($0) }
        find.tabs.onClose = { [weak self] in self?.closeTabs([$0]) }
        find.tabs.onCloseMany = { [weak self] in self?.closeTabs($0) }
        find.tabs.onRename = { [weak self] in self?.rename(tab: $0, to: $1) }
        find.tabs.onPin = { [weak self] in self?.selectTab($0, pin: true) }
        find.outlineItem.target = self
        find.outlineItem.isHidden = editor.highlighter.language != .markdown
        find.renderItem.target = self
        find.htmlMode = doc.htmlMode
        find.rendersModel = editor.rendersModel
        find.runItem.target = self
        find.tableFormatItem.onMenu = { [weak self] in self?.sheet?.formatMenu() }
        find.tableFormatItem.isHidden = sheet == nil
        find.addRowItem.target = self
        find.addRowItem.isHidden = sheet == nil
        showRunnable()
        find.renderItem.isHidden = !offersRendering
        find.onShown = { [weak self, weak find] shown in self?.root.strip = shown ? find?.strip : nil }
        let frame = window.frame, before = window.contentLayoutRect.height
        window.toolbarStyle = .unifiedCompact   // the lower of the two heights the system has for a bar that shares the title's row
        window.toolbar = find.toolbar
        find.showModel(model)
        if let fontPreview { find.showFont(fontPreview) }
        window.setFrame(frame, display: false)   // AppKit grows the window to keep the content size; keep the frame instead
        UserDefaults.standard.set(Double(max(0, before - window.contentLayoutRect.height)), forKey: "toolbarInset")
        root.topInset = 0
        raiseTitleBar()
        updateTabs()   // the file opened at launch was titled before there was a strip to name it in
        syncStatusBar()
    }

    @objc func find(_ sender: Any?) { find?.show(replace: false) }
    @objc func replace(_ sender: Any?) { find?.show(replace: true) }
    @objc func findNext(_ sender: Any?) { find?.isActive == true ? find?.next() : find?.show(replace: false) }
    @objc func findPrevious(_ sender: Any?) { find?.isActive == true ? find?.previous() : find?.show(replace: false) }
    private func toggleSearchOption(_ option: SearchOption) {
        if projectSearch.hasKeyboard { projectSearch.toggle(option) } else { find?.toggle(option) }
    }

    @objc func toggleMatchCase(_ sender: Any?) { toggleSearchOption(.matchCase) }
    @objc func toggleWords(_ sender: Any?) { toggleSearchOption(.words) }
    @objc func toggleRegex(_ sender: Any?) { toggleSearchOption(.regex) }

    // MARK: Search in the folder

    /// Go to File and Find in Files: one panel over the window, made on first use.
    private lazy var projectSearch: ProjectSearch = {
        let search = ProjectSearch()
        search.onOpen = { [weak self] file, at in
            guard let self else { return }
            let to = file.standardizedFileURL, here = to == self.url
            if !here { guard self.open(to), self.url == to else { return } }
            // A file opened anew has noted where it came from; one already on screen notes the place left now.
            if let at { self.editor.reveal(line: at.line, start: at.start, end: at.end, record: here) }
        }
        return search
    }()

    /// What is searched: the folder in the sidebar, else the repository the file is in, else the file's own folder.
    private var searchRoot: URL? {
        folder ?? url.flatMap { Git.root(of: $0.deletingLastPathComponent()) ?? $0.deletingLastPathComponent() }
    }

    @objc func goToFile(_ sender: Any?) { showProjectSearch(.files) }
    /// IDEA starts Find in Files with the text chosen in the editor, when it is on one line.
    @objc func findInFiles(_ sender: Any?) { showProjectSearch(.text, text: editor.selectedText) }
    /// The magnifier beside the folder's name: the panel as it was left, Files the first time.
    @objc func searchInFolder(_ sender: Any?) { showProjectSearch(projectSearch.mode) }

    private func showProjectSearch(_ mode: ProjectSearch.Mode, text: String? = nil) {
        endReview()
        guard let root = searchRoot else { NSSound.beep(); return }
        projectSearch.show(over: window, mode: mode, root: root, text: text)
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        buildMenu()
        if let path = Boot.argument, isDirectory(URL(fileURLWithPath: path)) { DispatchQueue.main.async { self.openFolder(URL(fileURLWithPath: path)) } }
        // A file named on the command line that Boot did not take (it is not text, or cannot be read): open(_:) says why.
        if url == nil, let path = Boot.argument, FileManager.default.fileExists(atPath: path), !isDirectory(URL(fileURLWithPath: path)) {
            DispatchQueue.main.async { self.open(URL(fileURLWithPath: path)) }
        }
        // Nothing named to open: the folder that was open last comes back — unless Finder hands over a file first.
        if let path = Boot.restored?.folder, isDirectory(URL(fileURLWithPath: path)) {
            DispatchQueue.main.async { if !self.openedByRequest { self.openFolder(URL(fileURLWithPath: path)) } }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(buildMenu), name: Keymap.changed, object: nil)
        // The side buttons of a mouse go Back and Forward, as in IDEA.
        NSEvent.addLocalMonitorForEvents(matching: .otherMouseDown) { [weak self] event in
            guard let self, event.window === self.window, event.buttonNumber == 3 || event.buttonNumber == 4 else { return event }
            self.travel(back: event.buttonNumber == 3)
            return nil
        }
        attachToolbar()
        if let url { NSDocumentController.shared.noteNewRecentDocumentURL(url) }
        Trace.mark("menu")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Trace.mark("did finish launching")
        refreshGit()   // after the first frame: the file opened at launch
        NotificationCenter.default.addObserver(self, selector: #selector(refreshGit), name: NSApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(checkDisk), name: NSApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(updateTabs), name: Settings.changed, object: nil)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        openedByRequest = true
        if let u = urls.first { open(u) }
    }

    // MARK: State

    private var openedByRequest = false

    /// Writes down where the caret is in the open file and what is open, for the next visit and the next launch.
    @objc private func remember() {
        if let url {
            let place = editor.place
            State.shared.note(file: url.path, line: place.line, column: place.column, top: place.top)
        }
        if !isOutside(doc) { State.shared.lastFile = url?.path }   // restore the folder’s file first
        State.shared.tabs = docs.compactMap { $0.url?.path }
        State.shared.save()
    }

    /// Puts the caret and the view where they were when the file was last open.
    private func comeBack(to url: URL, in d: Doc? = nil) {
        if let place = State.shared.place(of: url.path) { (d ?? doc).editor.restore(line: place.line, column: place.column, top: place.top) }
    }

    func applicationWillTerminate(_ notification: Notification) { databaseView?.close(); remember(); State.flush() }
    func applicationDidResignActive(_ notification: Notification) { remember(); autosaveAll() }

    // MARK: Autosave

    private lazy var idleSave = Autosave { [weak self] in self?.autosaveAll() }

    private func autosave(_ d: Doc) -> Bool {
        guard Autosave.enabled, d.saveIfUnchanged() else { return false }
        if d === doc { window.isDocumentEdited = false }
        return true
    }

    @objc func autosaveAll() {
        idleSave.start(docs) { [weak self] in
            guard let self else { return }
            window.isDocumentEdited = editor.isDirty
            updateTabs()
            tree?.refresh()
            refreshGit()
        }
    }

    @objc func toggleSideBySide(_ sender: Any?) {
        guard root.review != nil else { return }
        review?.toggleSideBySide()
    }
    @objc func toggleSoftWrap(_ sender: Any?) { Settings.softWrap.toggle() }
    @objc func toggleLineNumbers(_ sender: Any?) { Settings.lineNumbers.toggle() }
    @objc func toggleInvisibles(_ sender: Any?) { Settings.showInvisibles.toggle() }
    @objc func toggleMinimap(_ sender: Any?) { Settings.minimap.toggle() }
    @objc func toggleStatusBar(_ sender: Any?) {
        Settings.statusBar.toggle()
        syncStatusBar()
        updateTitle()   // the encoding moves between the title bar and the status bar
    }
    /// The right click in the text.
    private func editorMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ commands: Command...) {
            for c in commands { menu.addItem(withTitle: c.title, action: c.selector, keyEquivalent: "") }
        }
        add(.cut, .copy, .paste)
        menu.addItem(.separator())
        add(.goToDeclaration)
        menu.addItem(.separator())
        add(.revealInFinder)
        return menu
    }

    // MARK: Run

    /// What running the file on screen comes to (see `Runner.command`); nil — it is no script, or not on disk yet.
    private var runCommand: String? {
        guard refused == nil, let url else { return nil }
        let lines = editor.buffer.lines
        let first = lines.isEmpty ? [] : lines[0]
        if first.count > 200 && first.starts(with: [35, 33]) { return nil }
        return Runner.command(for: url, firstLine: String(decoding: first.prefix(200), as: UTF16.self))
    }

    /// The scripts of package.json, the targets of a Makefile: what the file on screen lists to run, as it reads now.
    private var runTargets: [Runner.Target] {
        guard refused == nil, let url, ["package.json", "Makefile", "makefile", "GNUmakefile"].contains(url.lastPathComponent), editor.buffer.lines.count < 20_000 else { return [] }
        return Runner.targets(for: url, text: String(decoding: editor.buffer.data(), as: UTF8.self))
    }

    /// Over a script the button runs it; over a file that lists things to run it is a pull-down of them.
    private func showRunnable() {
        guard let find else { return }
        let command = runCommand, lists = command == nil && !runTargets.isEmpty
        find.runItem.isHidden = command == nil && !lists
        find.runItem.toolTip = lists ? String(localized: .commandRun) : command.map { String(localized: .toolbarRunHelp($0)) }
        find.runItem.onMenu = lists ? { [weak self] in self?.runMenu() } : nil
    }

    private func runMenu() -> NSMenu? {
        let targets = runTargets
        guard !targets.isEmpty else { return nil }
        let menu = NSMenu()
        for (i, target) in targets.enumerated() {
            let item = menu.addItem(withTitle: target.name, action: #selector(runTarget(_:)), keyEquivalent: "")
            item.target = self
            item.tag = i
            item.subtitle = target.detail.map { $0.count > 80 ? $0.prefix(80) + "…" : $0 } ?? ""
            item.toolTip = target.command
        }
        return menu
    }

    @objc func runTarget(_ sender: NSMenuItem) { run(target: sender.tag) }

    private func run(target index: Int) {
        if editor.isDirty, !save() { return }   // the command reads the file from disk
        let targets = runTargets
        guard let url, targets.indices.contains(index) else { NSSound.beep(); return }
        launch(targets[index].command, for: url)
    }

    private func launch(_ command: String, for url: URL) {
        if ProcessInfo.processInfo.environment["MODEST_DUMP"] != nil {   // a test opens no terminal: it says what it would have run
            ran = "\(Runner.terminal()?.deletingPathExtension().lastPathComponent ?? "no terminal"): \(command) via \(Runner.script(command, in: url.deletingLastPathComponent())?.path ?? "nothing")"
            return
        }
        Runner.launch(command, in: url.deletingLastPathComponent())
    }

    /// Saved first, as IDEA does: it is the file on disk that runs.
    @objc func runFile(_ sender: Any?) {
        if runCommand == nil, !runTargets.isEmpty { find?.runItem.showMenu(); return }   // nothing to run by itself: which of them?
        guard runCommand != nil else { NSSound.beep(); return }
        if editor.isDirty, !save() { return }
        guard let url, let command = runCommand else { return }   // (saving may have made it another script)
        launch(command, for: url)
    }
    private var ran: String?

    @objc func toggleRenderMarkdown(_ sender: Any?) {
        sheet?.endEditing(commit: true)
        let position = sheet?.sourcePosition
        if let mode = doc.htmlMode, editor.highlighter.language == .light(.html) || doc.htmlOverride != nil {
            doc.htmlOverride = !mode
        } else {
            Settings.renderMarkdown.toggle()
        }
        find?.showRendering()
        showSheet()
        if let position, sheet == nil { editor.jump(to: position) }
        else { sheet?.follow(editor.caret, reveal: true) }
    }

    /// The table a CSV or TSV file is shown as while "rendered" is on, in the editor's place.
    private var sheet: Sheet? { willSet { sheet?.remember() } }
    private var page: Page?   // a Markdown file shown as a page
    private var html: HTMLPreview?
    private var previewFindTarget: (any PreviewFindTarget)? {
        if let html { return html }
        return page?.canvas
    }
    private var databaseView: DatabaseView? { root.notice as? DatabaseView }
    private var fontPreview: FontCanvas? { root.notice as? FontCanvas }
    private var model: ModelCanvas?
    private var picture: PictureCanvas?   // a picture file shown as the picture: in the notice's place, or — an SVG's — in the table's
    /// The text the table or the page was last read from: a buffer, and how many times it had been changed.
    /// `showSheet` comes with every change of the title — reading the text again each time made scrolling stutter.
    private var shownText: (buffer: ObjectIdentifier, edits: Int)?
    private func textIsShown() -> Bool {
        let now = (ObjectIdentifier(editor.buffer), editor.buffer.edits)
        defer { shownText = now }
        return shownText.map { $0 == now } ?? false
    }

    @objc func addTableRow(_ sender: Any?) { sheet?.add(below: true); sheet?.focus() }

    /// What stands in the editor's place while preview is on.
    private func showSheet() {
        defer {
            if root.review == nil { find?.showPage(previewFindTarget) }
            find?.addRowItem.isHidden = sheet == nil
            find?.tableFormatItem.isHidden = sheet == nil
        }
        let htmlMode = doc.htmlMode
        find?.htmlMode = htmlMode
        if htmlMode == true, loading == nil, let file = url {
            sheet = nil; page = nil
            if model != nil { model = nil; find?.showModel(nil) }
            if picture != nil { picture = nil; find?.showPicture(nil) }
            let unchanged = textIsShown()
            if let html, html.file == file, html.options == doc.htmlOptions, root.table === html, unchanged { return }
            html?.closePreview()
            let made = HTMLPreview(file: file, lines: editor.buffer.lines, options: doc.htmlOptions, permission: doc.htmlPermission ?? .init())
            made.onOptionsChange = { [weak self, weak made] options in
                guard let self, let made, html === made, root.review == nil, made.file == doc.url else { return }
                doc.htmlOptions = options
                showSheet()
            }
            made.onFailure = { [weak self, weak made] in
                guard let self, let made, html === made else { return }
                doc.htmlOptions = .init()
                doc.htmlOverride = false
                showSheet()
            }
            html = made
            editor.focusProxy = made
            root.table = made
            if window.firstResponder === editor { window.makeFirstResponder(made) }
            updateStatus()
            return
        }
        if let html { html.closePreview(); self.html = nil }
        let render = Settings.renderMarkdown && refused == nil
        // The importer reads the file independently of the editor's staged text load.
        if render, editor.rendersModel, let file = url, !doc.vacant {
            sheet = nil; page = nil
            let unchanged = textIsShown()
            if let model, model.url == file, root.table === model, unchanged { return }
            if picture != nil { picture = nil; find?.showPicture(nil) }
            root.table = showModel(file, draft: editor.isDirty ? editor.buffer.lines : nil)
            return
        }
        if model != nil, !doc.refusedModel { model = nil; find?.showModel(nil) }
        let shows = render && loading == nil
        if shows, editor.rendersPicture, let file = url, !doc.vacant {   // an SVG: the picture it draws, read from the file as saved
            sheet = nil; page = nil
            if let picture, picture.url == file, root.table === picture { return }
            root.table = showPicture(file)
            return
        }
        if picture != nil, refused == nil { picture = nil; find?.showPicture(nil) }
        if shows, let format = editor.sheetFormat {
            page = nil
            if let sheet, sheet.editor === editor, sheet.showsCurrentBuffer, sheet.format == format { if !textIsShown() { sheet.changed() }; return }
            let prepared = editor.preparedSheet
            editor.preparedSheet = nil
            let made = Sheet(editor: editor, separator: format.separator, prepared: prepared?.format == format && editor.buffer.edits == 0 ? prepared : nil)
            made.onFormat = { [weak self] position in
                guard let self else { return }
                editor.detectTableFormat(for: doc.shown, force: true)
                updateTitle()
                if let position { sheet?.follow(position, reveal: true) }
            }
            made.onCursor = { [weak self] in self?.updateStatus() }
            made.onSortBusy = { [weak self] busy in self?.find?.tableFormatItem.setBusy(busy) }
            sheet = made
            _ = textIsShown()
            root.table = made.view
            made.focus()
            updateStatus()
            return
        }
        if shows, editor.highlighter.language == .markdown, !doc.vacant {
            sheet = nil
            if let page, page.editor === editor { if !textIsShown() { page.changed() }; return }
            let made = Page(editor: editor, file: doc.shown)
            made.onOpen = { [weak self] url, at in
                guard let self, self.open(url) else { return }
                if let at { self.editor.goTo(line: at.line, column: at.column) }
            }
            page = made
            _ = textIsShown()
            root.table = made.view
            made.focus()
            updateStatus()
            return
        }
        guard sheet != nil || page != nil || root.table != nil else { return }
        sheet = nil
        page = nil
        root.table = nil
        window.makeFirstResponder(editor)
        updateStatus()
    }
    @objc func toggleSyntaxErrors(_ sender: Any?) { Settings.syntaxErrors.toggle() }

    @objc func toggleProjectFiles(_ sender: Any?) {
        if let w = tree?.view.frame.width, w >= 160 { UserDefaults.standard.set(Double(w), forKey: "sidebarWidth") }
        split?.toggleSidebar(sender)
    }

    private func isDirectory(_ u: URL) -> Bool {
        (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    }

    // MARK: Files from outside the folder

    /// A file from outside the open folder — found in Finder, named in the terminal, picked with ⌘O — is opened
    /// in a tab of its own beside the one on screen, and closing it goes back to
    /// the tab it was opened from. It looks like any other tab. Without a folder nothing is outside.
    private var folderPath: String?   // the open folder with its symlinks resolved, "/" ended
    private func isOutside(_ u: URL) -> Bool {
        guard let folderPath else { return false }
        return !(u.resolvingSymlinksInPath().standardizedFileURL.path + "/").hasPrefix(folderPath)
    }
    private func isOutside(_ d: Doc) -> Bool { d.shown.map(isOutside) ?? false }

    // MARK: Folder

    /// Shows a folder as a tree in the sidebar. The sidebar and its split view are built on first use.
    private func openFolder(_ u: URL) {
        endReview()
        let u = u.standardizedFileURL   // "samples/.." names its parent, not ".."
        if tree == nil {
            let tree = FileTreeController()
            tree.onOpen = { [weak self] file in self?.open(file, preview: true) ?? false }
            tree.onPin = { [weak self] file in self?.open(file) ?? false }
            tree.onHistory = { [weak self] in self?.showCommits() }
            tree.onRoot = { [weak self] folder in self?.openTreeFolder(folder) }
            tree.onRename = { [weak self] old, new in self?.renamed(old, to: new) }
            tree.hasDirtyDocument = { [weak self] path in
                self?.docs.contains { $0.editor.isDirty && $0.containsFile(under: path) } == true
            }
            tree.onDelete = { [weak self] gone in self?.deleted(gone) }
            tree.onBrowse = { [weak self, weak tree] file in
                let opened = self?.open(file, preview: true) ?? false
                tree?.focus()   // open(_:) hands the keyboard to the editor; the arrows are still walking the tree
                return opened
            }
            let content = NSViewController()
            content.view = root
            let split = NSSplitViewController()
            let sidebar = NSSplitViewItem(sidebarWithViewController: tree)
            sidebar.minimumThickness = Limits.minimumSidebarWidth   // narrower, the buttons over it crowd and then the last (the "…") silently drops out
            sidebar.maximumThickness = 480
            split.addSplitViewItem(sidebar)
            split.addSplitViewItem(NSSplitViewItem(viewController: content))
            self.split = split
            let frame = window.frame
            window.styleMask.insert(.fullSizeContentView)   // the sidebar runs the full height, under the toolbar
            window.contentViewController = split
            window.setFrame(frame, display: true)            // a new content controller resizes the window to its own liking
            find?.insertSidebarItems()
            find?.showTreeOptions(!sidebar.isCollapsed)
            sidebarWatch = sidebar.observe(\.isCollapsed, options: [.new]) { [weak self] item, _ in
                // It says how the tree is shown: no tree, no button. Opening, the button comes once the sidebar
                // is as wide as it will be — shown at once, it lands on the toggle and slides out from under it.
                guard !item.isCollapsed else {
                    MainActor.assumeIsolated { self?.find?.showTreeOptions(false) }
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                    if self?.split?.splitViewItems.first?.isCollapsed == false { self?.find?.showTreeOptions(true) }
                }
            }
            let width = UserDefaults.standard.double(forKey: "sidebarWidth")
            split.splitView.setPosition(max(width, Limits.initialSidebarWidth), ofDividerAt: 0)
            root.arrange()
            window.makeFirstResponder(editor)
            self.tree = tree
        }
        folder = u
        gitRoot = nil
        branch = nil
        tree?.checkout = nil
        leftBelow = []   // another folder altogether, unless the ↑ or its way back says otherwise after this
        refreshScopes()
        let resolved = u.resolvingSymlinksInPath().standardizedFileURL.path
        folderPath = resolved == "/" ? "/" : resolved + "/"
        State.shared.note(folder: u.path)
        State.shared.save()
        tree?.show(u, revealing: doc.shown)
        NSDocumentController.shared.noteNewRecentDocumentURL(u)
        updateTitle()
        refreshGit()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        !window.isVisible || confirmDiscardAll() ? .terminateNow : .terminateCancel
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        remember()
        return confirmDiscardAll()
    }
    func windowDidMove(_ notification: Notification) { saveFrame() }
    func windowDidEndLiveResize(_ notification: Notification) { saveFrame() }
    private func saveFrame() {
        UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: "windowFrame")
        if let w = tree?.view.frame.width, w >= 160 { UserDefaults.standard.set(Double(w), forKey: "sidebarWidth") }
    }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    // MARK: Commit review

    private func showCommits() {
        guard let gitRoot, let branch, let folder, commitHistory == nil else { return }
        let picker = reviewHistory ?? CommitHistory(root: gitRoot, branch: branch) { [weak self] commits, tips in
            guard let self, self.folder == folder, self.gitRoot == gitRoot, !commits.isEmpty else { return }
            self.startReview(commits, tips: tips, in: gitRoot)
        }
        picker.onClose = { [weak self] accepted in
            guard let self else { return }
            if accepted { reviewHistory = commitHistory }
            commitHistory = nil
        }
        commitHistory = picker
        picker.show(over: window)
    }

    private func startReview(_ commits: [Git.Commit], tips: [String], in repository: URL) {
        guard let tree else { return }
        let mode = CommitReview(root: repository, commits: commits, tree: tree)
        mode.onNavigate = { [weak self] commit in
            guard let self, self.gitRoot == repository else { return }
            self.reviewHistory?.follow(commit)
            self.startReview([commit], tips: tips, in: repository)
        }
        mode.onDone = { [weak self] in self?.endReview() }
        mode.diff.onCancel = { [weak self] in
            if self?.find?.isActive == true { self?.find?.close() } else { self?.endReview() }
        }
        mode.onSelect = { [weak self] in self?.showDiff() }
        mode.onImageChange = { [weak self, weak mode] in
            guard let self, let mode, root.review === mode.body else { return }
            find?.showReviewPicture(mode.image)
        }
        mode.onTabsChanged = { [weak self] in self?.updateTabs() }
        review = mode
        showDiff()
        mode.start(tips: tips)
    }

    private func showDiff() {
        guard let review else { return }
        if root.review !== review.body {
            if find?.isActive == true { find?.close() }
            if root.review == nil { beforeReview = window.firstResponder }
            root.review = review.body
            find?.showPage(nil)
            find?.editor = review.diff
            find?.showingDiff = true
            find?.showReviewPicture(review.image)
            window.representedURL = nil
            window.isDocumentEdited = false
        }
        window.title = review.current?.name ?? String(localized: .gitCommitReview)
        updateTabs()
    }

    private func hideDiff() {
        guard root.review != nil else { return }
        if find?.isActive == true { find?.close() }
        root.review = nil
        find?.editor = editor
        find?.showingDiff = false
        find?.showReviewPicture(nil)
        find?.showPage(previewFindTarget)
        tree?.deselectReviewFile()
    }

    private func endReview() {
        commitHistory?.close()
        reviewHistory = nil
        guard review != nil else { return }
        let wasShowingDiff = root.review != nil
        hideDiff()
        tree?.showReview(nil)
        review = nil
        updateTitle()
        if wasShowingDiff { window.makeFirstResponder(beforeReview ?? editor) }
        beforeReview = nil
    }

    // MARK: The folder tree's buttons

    private func openTreeFolder(_ url: URL) {
        openFolder(url)
        tree?.focus()
    }

    /// The tree moves one level up: the folder that holds the one shown.
    @objc func showEnclosingFolder(_ sender: Any?) {
        guard let folder, folder.path != "/" else { NSSound.beep(); return }
        let below = leftBelow + [folder]
        openTreeFolder(folder.deletingLastPathComponent())
        leftBelow = below
    }

    /// The folders the ↑ went up from, the last one last. They are a way back only until something is done up here —
    /// a click anywhere but on the two buttons, a key: after that "back" would no longer say where to.
    private var leftBelow = [URL]() {
        didSet {
            tree?.backTarget = leftBelow.last
            if leftBelow.isEmpty, let watch = stepWatch {
                NSEvent.removeMonitor(watch)
                stepWatch = nil
            } else if !leftBelow.isEmpty, stepWatch == nil {
                stepWatch = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
                    guard let self, event.window === self.window else { return event }
                    let hit = event.type == .keyDown ? nil : self.window.contentView?.superview?.hitTest(event.locationInWindow)
                    if self.tree?.isStep(hit) != true { self.leftBelow = [] }
                    return event
                }
            }
        }
    }
    private var stepWatch: Any?

    /// Down again, into the folder the ↑ came from.
    @objc func showFolderBack(_ sender: Any?) {
        guard let last = leftBelow.last else { return }
        let below = Array(leftBelow.dropLast())
        openTreeFolder(last)
        leftBelow = below
    }
    @objc func toggleTreeGitMarks(_ sender: Any?) { Settings.treeGitMarks.toggle() }
    @objc func toggleTreeHiddenFiles(_ sender: Any?) { Settings.treeHiddenFiles.toggle() }
    @objc func toggleTreeIgnoredFiles(_ sender: Any?) { Settings.treeIgnoredFiles.toggle() }
    @objc func toggleTreeCompactFolders(_ sender: Any?) { Settings.treeCompactFolders.toggle() }
    @objc func showTreeDetail(_ sender: NSMenuItem) { Settings.treeDetail = sender.representedObject as? String ?? "size" }

    /// Renames a tab's file on disk, beside where it is, as the tree's Rename does; the tab, the tree and the
    /// history follow it. A name already taken, or no permission: a beep, and the old name stays.
    private func rename(tab i: Int, to name: String) {
        guard docs.indices.contains(i), let old = docs[i].url, name != ".", name != "..", FileNameFormatter.allows(name) else { NSSound.beep(); return }
        let target = old.deletingLastPathComponent().appendingPathComponent(name)
        do { try FileManager.default.moveItem(at: old, to: target) } catch { NSSound.beep(); return }
        tree?.moved(old, to: target)
        renamed(old, to: target)
    }

    /// A file or folder was renamed in the tree or from its tab. The open document follows it when it is that file
    /// or inside that folder: its text, unsaved changes included, stays as it is under the new name.
    private func renamed(_ old: URL, to new: URL) {
        func moved(_ u: URL?) -> URL? {
            guard let u, u.path == old.path || u.path.hasPrefix(old.path + "/") else { return nil }
            return URL(fileURLWithPath: new.path + u.path.dropFirst(old.path.count))
        }
        for d in docs {
            if let to = moved(d.refused) { d.refused = to }
            if let to = moved(d.url) {
                d.url = to
                if d.loading != nil { d.loading = to }
                if !d.unread && d.loading == nil {
                    // Keep the last read version. A move can also change the text.
                    d.editor.setLanguage(Language(url: to, lines: d.editor.buffer.lines))
                }
                State.shared.note(file: to.path)
            }
        }
        remember()
        updateTitle()
        refreshGit()
    }

    /// Keep unsaved documents open, including those behind a preview.
    private func deleted(_ gone: URL) {
        let shown = doc
        let closed = docs.filter { $0.shouldCloseAfterTrash(gone) }
        let ids = Set(closed.map(\.id))
        docs.removeAll { ids.contains($0.id) }
        if docs.isEmpty {
            let empty = Doc()
            wire(empty)
            docs = [empty]
        }
        show(docs.firstIndex { $0 === shown } ?? min(current, docs.count - 1), leaving: false)
        for d in closed { d.discard() }
    }

    // MARK: Files that do not open

    /// What stands in the editor's place: why a file is not shown, or that no file is open — or nothing, the editor itself.
    private func showNotice() {
        let previousFont = fontPreview
        defer { if previousFont !== fontPreview { find?.showFont(fontPreview) } }
        if let file = doc.refused, doc.refusedDatabase {
            if picture != nil { picture = nil; find?.showPicture(nil) }
            if databaseView?.url != file {
                let made = DatabaseView(url: file, pageSize: doc.databasePageSize)
                made.onPageSize = { [weak doc] size in doc?.databasePageSize = size }
                made.onCursor = { [weak self] in self?.updateStatus() }
                root.notice = made
                editor.focusProxy = made.canvas
                DispatchQueue.main.async { [weak self, weak made] in
                    guard let self, let made, let window = made.window, self.databaseView === made else { return }
                    let holder = window.firstResponder
                    if holder == nil || holder === window || holder === self.editor { window.makeFirstResponder(made.canvas) }
                }
            }
        } else if let file = doc.refused, FontFile.handles(file), doc.refusedReason == String(localized: .fileNotText) {
            if picture != nil { picture = nil; find?.showPicture(nil) }
            if fontPreview?.url != file {
                let made = FontCanvas(url: file)
                made.onChange = { [weak self, weak made] in
                    guard let self, let made, fontPreview === made else { return }
                    root.noticeField = made.sampleField
                    find?.showFont(made)
                    updateStatus()
                }
                root.notice = made
                editor.focusProxy = made
                DispatchQueue.main.async { [weak self, weak made] in
                    guard let self, let made, let window = made.window, self.fontPreview === made else { return }
                    let holder = window.firstResponder
                    if holder == nil || holder === window || holder === self.editor { window.makeFirstResponder(made) }
                }
            }
        } else if let file = doc.refused, doc.refusedModel {
            if picture != nil { picture = nil; find?.showPicture(nil) }
            if (root.notice as? ModelCanvas)?.url != file { root.notice = showModel(file) }
        } else if let file = doc.refused, doc.refusedPicture {   // not text, but a picture: it is shown
            if (root.notice as? PictureCanvas)?.url != file { root.notice = showPicture(file) }
        } else if let file = doc.refused {
            if picture != nil, root.notice === picture { picture = nil; find?.showPicture(nil) }
            if (root.notice as? NoticeView)?.url != file || (root.notice as? NoticeView)?.reason != doc.refusedReason {
                root.notice = NoticeView(url: file, reason: doc.refusedReason)
            }
        } else if doc.vacant {
            if folder != nil {
                if (root.notice as? VacantView)?.text != String(localized: .menuSelectAFile) { root.notice = VacantView(text: String(localized: .menuSelectAFile)) }
            } else {
                // The lists are the state's, as it is in memory: nothing is read for them.
                let recent = WelcomeView.Recent(folders: Array(State.shared.folders.prefix(Limits.recentFolders)), files: State.shared.files.prefix(Limits.welcomeFiles).map(\.path))
                if (root.notice as? WelcomeView)?.recent != recent {
                    root.notice = WelcomeView(recent: recent) { [weak self] url in _ = self?.open(url) }
                }
            }
            if window.firstResponder === editor { window.makeFirstResponder(tree?.view.window == nil ? nil : window) }   // nothing to type into
        } else if root.notice != nil {
            root.notice = nil
        }
        if doc.refused == nil, let picture, root.table !== picture { self.picture = nil; find?.showPicture(nil) }
    }

    private func showModel(_ file: URL, draft: TextLines? = nil) -> ModelCanvas {
        let made = ModelCanvas(url: file, draft: draft)
        made.onChange = { [weak self, weak made] in
            guard let self, let made, model === made else { return }
            find?.showModel(made)
            updateStatus()
        }
        model = made
        editor.focusProxy = made
        find?.showModel(made)
        DispatchQueue.main.async { [weak self, weak made] in
            guard let self, let made, let window = made.window, self.model === made else { return }
            let holder = window.firstResponder
            if holder == nil || holder === window || holder === self.editor { window.makeFirstResponder(made) }
        }
        return made
    }

    /// A picture's view, with the toolbar's buttons and the status bar following it. A file that cannot be read as
    /// a picture after all gets the notice that it is not text.
    private func showPicture(_ file: URL) -> PictureCanvas {
        let made = PictureCanvas(url: file)
        made.onChange = { [weak self, weak made] in
            guard let self, let made, self.picture === made else { return }
            self.find?.showPicture(made)
            self.updateStatus()
        }
        made.onFail = { [weak self, weak made] in
            guard let self, let made, self.picture === made else { return }
            self.picture = nil
            self.find?.showPicture(nil)
            if self.doc.refused == file { self.doc.refusedPicture = false; self.showNotice() } else if self.root.table === made { self.root.table = nil }
        }
        picture = made
        find?.showPicture(made)
        // The keys go to the picture only from the editor it took the place of: arrows walking the tree stay the tree's.
        DispatchQueue.main.async { [weak self, weak made] in
            guard let self, let made, let window = made.window, self.picture === made else { return }
            let holder = window.firstResponder
            if holder == nil || holder === window || holder === self.editor { window.makeFirstResponder(made) }
        }
        updateStatus()
        return made
    }


    /// Says in the editor's place why `file` is not shown; nil takes the notice away.
    private func refuse(_ file: URL?, because reason: String = "", database: Bool = false) {
        guard file != nil || refused != nil else { return }
        if refused != file { doc.databasePageSize = nil }
        refused = file
        doc.refusedReason = reason
        doc.refusedDatabase = database
        doc.refusedModel = file.map { ModelFile.handles($0) && reason == String(localized: .fileNotText) } ?? false
        doc.refusedPicture = file.map { PictureCanvas.handles($0) && reason == String(localized: .fileNotText) } ?? false
        showNotice()
        tree?.select(file ?? url)
        updateTitle()
        if file == nil { window.makeFirstResponder(editor) }
    }

    // MARK: Large files

    /// Reads all of `data` into lines on a background thread and hands them to the editor, which keeps
    /// the caret and the view where they are. If nothing was touched meanwhile, the place the file was
    /// left at last time is restored, as it is for a small file.
    private func loadRest(of file: URL, _ data: Data, as forced: FileEncoding? = nil) {
        let d = doc
        d.loading = file
        d.loadRequest += 1
        let request = d.loadRequest, prefer = d.encoding   // (what the start looked like; the whole may say otherwise)
        let language = d.editor.highlighter.language
        let index = DocumentFile.shouldIndex(bytes: data.count, language: language)
        let render = Settings.renderMarkdown
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak d] in
            let decoded = TextBuffer.decode(data, as: forced, prefer: prefer, index: index)
                ?? DecodedText(buffer: TextBuffer(data: data), encoding: prefer, exact: false)
            let table = render ? Delimited.separator(for: file, lines: decoded.buffer.lines).map { Delimited.Records(decoded.buffer.lines, Delimited($0)) } : nil
            DispatchQueue.main.async { [weak self, weak d] in
                let whole = decoded.buffer
                guard let self, let d, request == d.loadRequest, let file = d.url, d.loading == file else { return }   // another file was opened meanwhile
                let untouched = d.editor.isUntouched
                Trace.mark("whole file read, \(whole.lines.count) lines, indexed \(whole.lines.indexed)")
                d.encoding = decoded.encoding
                d.editor.finishLoading(whole, language: Language(url: file, lines: whole.lines, bytes: data.count))
                d.editor.preparedSheet = table
                d.editor.readOnly = !decoded.exact
                d.loading = nil
                if untouched { comeBack(to: file, in: d) }
                guard d === doc else { d.editor.suspendIfDetached(); return }
                // Replacing the partial text buffer does not invalidate the same file's preview.
                if model?.url == file, root.table === model { _ = textIsShown() }
                updateTitle()
                checkDisk()
                askGit(whole: false)
            }
        }
    }

    // MARK: Disk

    /// Watches the open folder and the folder of the open file: other programs — an agent, git, a build —
    /// change files while they are on screen.
    private func watch() {
        var folders = [String]()
        if let folder { folders.append(folder.resolvingSymlinksInPath().path) }
        if let dir = url?.deletingLastPathComponent().resolvingSymlinksInPath().path,
           !folders.contains(where: { dir == $0 || dir.hasPrefix($0 + "/") }) { folders.append(dir) }
        guard folders != watched else { return }
        watched = folders
        watcher = folders.isEmpty ? nil : Watcher(folders) { [weak self] paths in self?.diskChanged(paths) }
    }

    private func diskChanged(_ paths: [String]) {
        checkDisk()
        if paths.contains(where: { !$0.contains("/.git/") }) { treeChanged = true }
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(folderChanged), object: nil)
        perform(#selector(folderChanged), with: nil, afterDelay: 0.3)
    }

    @objc private func folderChanged() {
        if treeChanged { tree?.refresh() }
        treeChanged = false
        refreshGit()
    }

    @objc private func checkDisk() {
        guard loading == nil, let original = url else { return }
        var current = Stamp(original)
        if current == nil, let moved = doc.movedPath(), !docs.contains(where: { $0.url == moved }) {
            renamed(original, to: moved)
            current = Stamp(moved)
            if editor.isDirty { idleSave.schedule() }
        }
        guard let url else { return }
        if doc.missing != (current == nil) {
            doc.missing = current == nil
            updateTabs()
        }
        guard let now = current else { return }
        let locked = !Stamp.writable(url)
        if locked != editor.fileReadOnly {
            editor.fileReadOnly = locked
            updateTitle()
            if !locked && editor.isDirty { idleSave.schedule() }
        }
        let d = doc
        guard now != onDisk, now != declined, !d.checking else { return }
        d.checking = true
        let check = DiskCheck(d, url: url, stamp: now)
        Task { [weak self, weak d] in
            let revision = await check.read()
            d?.checking = false
            guard let self, let d, doc === d else { return }
            guard let revision else {
                if !check.current(in: d) { checkDisk() }
                return
            }
            switch check.apply(revision, to: d) {
            case .stale: checkDisk()
            case .conflict: askReload(check, revision, in: d)
            case .accepted:
                if editor.isDirty { idleSave.schedule() }
                updateTitle()
                refreshGit()
            }
        }
    }

    private func askReload(_ check: DiskCheck, _ revision: DiskCheck.Revision, in d: Doc) {
        updateTabs()
        let (rect, view) = askPlace
        Popup.Question.ask(String(localized: .fileChanged(check.url.lastPathComponent)), detail: String(localized: .fileReloadWarning),
                           answers: [.init(String(localized: .actionReload))], cancel: String(localized: .menuKeepMine), under: rect, of: view) { [weak self] _ in
            guard let self, self.doc === d, self.declined == check.stamp, check.apply(revision, to: d, discardLocal: true) == .accepted else { return }
            self.updateTitle()
            self.refreshGit()
        }
    }

    /// Where a question about the file on screen is asked: under its tab, else at the top of the editor's place.
    private var askPlace: (NSRect, NSView) {
        if let tabs = find?.tabs, let rect = tabs.place(of: current) { return (rect, tabs) }
        let bounds = root.bounds, top = root.isFlipped ? bounds.minY + root.topInset : bounds.maxY - root.topInset
        return (NSRect(x: bounds.minX, y: top, width: bounds.width, height: 0), root)
    }

    // MARK: Git

    /// Asks git, off the main thread, what the open file is in HEAD, what changed in the open folder and
    /// which branch this is — whenever any of it may have moved: a file saved, files changed on disk, the app
    /// coming back to the front.
    @objc private func refreshGit() { askGit(whole: true) }

    /// Another file of the same repository on screen moves neither the branch nor the folder's status: then
    /// git is asked for that file's HEAD alone — one process, not three, and nothing in the title bar stirs.
    private func askGit(whole: Bool) {
        gitRequest += 1
        if whole { gitStale = true }
        let request = gitRequest, d = doc, file = url, folder = folder, known = committed, stale = gitStale, last = gitRoot, encoding = doc.encoding
        let cached = tree?.workingStatus
        // A decoded HEAD and a whole-file diff would defeat the indexed buffer.
        let compare = loading == nil && !editor.buffer.lines.indexed
        Git.queue.async { [self] in
            let fileRoot = file.flatMap { Git.root(of: $0.deletingLastPathComponent()) }
            let folderRoot = folder.flatMap { Git.root(of: $0) }
            // With a folder open, only its repository determines the branch shown in the sidebar.
            let top = folder != nil ? folderRoot : fileRoot, everything = stale || top != last
            let status = everything ? folderRoot.flatMap { Git.status(root: $0) } : cached
            let version = compare ? file.flatMap { f in fileRoot.map { Git.baseline(of: f, root: $0, status: $0 == folderRoot ? status : nil) } } : nil
            let head = version?.data
            let lines = head != known ? head.flatMap { TextBuffer.decode($0, as: encoding)?.buffer.lines } : nil
            let checkout = everything ? top.flatMap { Git.checkout(root: $0) } : nil
            DispatchQueue.main.async { [self] in
                guard request == gitRequest else { return }   // (what was not read stays stale for the request that is current)
                if head != known, d.loading == nil, d.url == file {   // (a file still being read is compared once it is whole)
                    d.committed = head
                    d.editor.setBaseline(lines)
                }
                root.move = version?.move
                guard everything else { return }
                gitStale = false
                gitRoot = top
                tree?.workingStatus = status
                tree?.checkout = checkout
                if self.branch != checkout?.name { self.branch = checkout?.name; updateTitle() }
            }
        }
    }
    private var gitStale = true, gitRoot: URL?   // whether the status and branch on screen may be old, and whose they are

    // MARK: File

    /// UTF-8 goes without saying; another encoding is named, and a file not to be edited says why. With the
    /// status bar on, it says all that instead.
    private var encodingNote: String? {
        if Settings.statusBar { return nil }
        return readOnlyNote ?? (doc.encoding != .utf8 && !doc.vacant ? doc.encoding.name : nil)
    }
    private var readOnlyNote: String? { editor.readOnly ? String(localized: .fileReadOnly(doc.encoding.name)) : nil }

    // MARK: Status bar

    /// Builds the status bar or takes it away, as the setting says. Built after the first frame, with the toolbar.
    private func syncStatusBar() {
        root.keepsStatusRoom = Settings.statusBar
        if Settings.statusBar, root.status == nil {
            let bar = StatusBar()
            bar.position.target = self
            bar.position.action = #selector(goToLine(_:))
            bar.position.toolTip = String(localized: .menuGoToLineColumn)
            bar.encoding.target = self
            bar.encoding.action = #selector(showEncodingMenu(_:))
            bar.encoding.toolTip = String(localized: .menuFileEncoding)
            root.status = bar
        } else if !Settings.statusBar {
            root.status = nil
        }
        updateStatus()
    }

    /// What the status bar says about the tab on screen. Comes on every caret move: only cheap things here.
    private func updateStatus() {
        guard let bar = root.status, sheet?.applying != true else { return }
        if let grid = databaseView {
            bar.show(total: grid.status, position: grid.positionStatus, encoding: String(localized: .gitReadOnly), warning: nil)
            return
        }
        if let fontPreview {
            bar.show(total: fontPreview.status, position: "", encoding: "", warning: nil)
            return
        }
        if let model, model.window != nil {
            bar.show(total: model.sizeStatus, position: model.zoomStatus, encoding: "", warning: nil)
            return
        }
        if let picture, picture.window != nil {
            bar.show(total: picture.sizeStatus, position: picture.zoomStatus, encoding: "", warning: nil)
            return
        }
        let shown = !doc.vacant && refused == nil
        let total = sheet.map { String(localized: .statusRows($0.order.count)) + ", " + String(localized: .statusColumns($0.columns)) }
            ?? String(localized: .statusLines(editor.buffer.lines.count))
        bar.show(total: shown ? total : "", position: shown ? sheet?.positionStatus ?? editor.positionStatus : "", encoding: shown ? doc.encoding.name : "", warning: shown ? readOnlyNote ?? sheet?.warning : nil)
    }

    /// A click on the encoding in the status bar: the File menu's Reopen and Convert, over the click.
    @objc func showEncodingMenu(_ sender: NSButton) {
        let menu = NSMenu()
        for (title, reopen) in [(String(localized: .menuReopenWithEncoding), true), (String(localized: .menuConvertToEncoding), false)] {
            let sub = NSMenu(title: title)
            fillEncodings(sub, reopen: reopen)
            menu.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = sub
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: sender)
    }

    private func fillEncodings(_ menu: NSMenu, reopen: Bool) {
        menu.removeAllItems()
        for (i, e) in FileEncoding.offered.enumerated() {
            // Reading again, a mark is found where there is one: the list has no marked twins to choose between.
            if reopen && e.bom { continue }
            let item = menu.addItem(withTitle: e.name, action: reopen ? #selector(reopenEncoding(_:)) : #selector(convertEncoding(_:)), keyEquivalent: "")
            item.representedObject = i
            item.state = (reopen ? e.encoding == doc.encoding.encoding : e == doc.encoding) ? .on : .off
        }
    }

    /// The file on screen has a rendered view and a source to go between. A raster picture or a notice over the tab has not,
    /// whatever the document under it is.
    private var offersRendering: Bool { refused == nil && (editor.hasRendering || doc.htmlMode != nil) }

    private func updateTitle() {
        guard root.review == nil else { updateTabs(); return }
        showNotice()
        window.title = doc.vacant ? folder?.lastPathComponent ?? "Modest" : doc.title
        find?.outlineItem.isHidden = editor.highlighter.language != .markdown
        editor.detectTableFormat(for: doc.shown)
        editor.rendersModel = refused == nil && url.map { ModelFile.handles($0) && $0.pathExtension.lowercased() != "abc" } == true
        find?.rendersModel = editor.rendersModel
        editor.rendersPicture = refused == nil && url?.pathExtension.lowercased() == "svg"
        showSheet()
        find?.rendersTable = editor.sheetFormat != nil
        find?.renderItem.isHidden = !offersRendering
        showRunnable()
        find?.showErrors(refused == nil ? editor.errorStatus : nil)   // the errors have a button of their own, and their list under it
        window.representedURL = doc.shown
        window.isDocumentEdited = editor.isDirty
        updateTabs()
        updateStatus()
        watch()
    }

    /// Show the dot when edits need a manual save, including conflicts and hard links.
    /// With autosave on the dot would only blink while typing, as IDEA's tabs do not.
    private func unsaved(_ d: Doc) -> Bool {
        d.editor.isDirty && !(Autosave.enabled && !d.missing && !d.editor.readOnly && d.url != nil && d.onDisk?.links == 1 && d.declined == nil)
    }

    /// The tabs, and at their right end the branch and what the editor on screen reports.
    @objc private func updateTabs() {
        guard let tabs = find?.tabs else { return }
        var counts = [String: Int]()
        let titles = docs.map { d in
            let title = d.title
            counts[title, default: 0] += 1
            return title
        }
        var fresh: [TabStrip.Tab] = documentTabCount == 0 ? [] : zip(docs, titles).map { d, title in
            TabStrip.Tab(title: title, detail: counts[title, default: 0] > 1 ? d.shown?.deletingLastPathComponent().lastPathComponent : nil,
                         path: d.shown?.path, dirty: unsaved(d), preview: d.preview, outside: isOutside(d))
        }
        if let review { fresh += review.tabs }
        if fresh != tabs.tabs { tabs.tabs = fresh }
        let selected = activeTab
        if tabs.selected != selected { tabs.selected = selected }
        if root.review != nil {
            if tabs.status != nil { tabs.status = nil }
            return
        }
        let font = NSFont.systemFont(ofSize: 11.5)
        let status = NSMutableAttributedString()
        func say(_ text: String, _ color: NSColor) {
            if status.length > 0 { status.append(NSAttributedString(string: "   ")) }
            status.append(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]))
        }
        if let branch = barBranch {
            let symbol = FileIcon.branch
            let tinted = NSImage(size: symbol.size, flipped: false) { rect in
                symbol.draw(in: rect)
                NSColor.secondaryLabelColor.set()
                rect.fill(using: .sourceIn)
                return true
            }
            let attachment = NSTextAttachment()
            attachment.image = tinted
            attachment.bounds = NSRect(x: 0, y: -3, width: symbol.size.width, height: symbol.size.height)
            status.append(NSAttributedString(attachment: attachment))
            status.append(NSAttributedString(string: " " + branch, attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor]))
        }
        if loading != nil { say(String(localized: .fileLoading), .secondaryLabelColor) }
        if let note = encodingNote { say(note, editor.readOnly ? .systemOrange : .secondaryLabelColor) }
        let now = status.length > 0 ? status : nil
        if now != tabs.status { tabs.status = now }
    }

    // MARK: Tabs

    /// Historical tabs follow document tabs. They never enter the saved session or document undo history.
    private var documentTabCount: Int { docs.count == 1 && doc.vacant ? 0 : docs.count }
    private var tabCount: Int { find?.tabs.tabs.count ?? documentTabCount }
    private var activeTab: Int {
        guard root.review != nil else { return current }
        return review?.selectedTab.map { documentTabCount + $0 } ?? -1
    }

    private func selectTab(_ index: Int, pin: Bool = false) {
        guard index >= 0 else { return }
        if index >= documentTabCount {
            review?.showTab(index - documentTabCount, pin: pin)
        } else {
            if pin { docs[index].preview = false }
            show(index)
        }
    }

    private func closeTabs(_ indices: [Int]) {
        let count = documentTabCount
        let documents = indices.filter { $0 >= 0 && $0 < count }.map { docs[$0] }
        let revisions = indices.filter { $0 >= count }.map { $0 - count }
        let wasShowingDiff = root.review != nil
        for d in documents {
            if let i = docs.firstIndex(where: { $0 === d }), !close(tab: i) { return }
        }
        review?.closeTabs(revisions)
        if wasShowingDiff || documentTabCount == 0, root.review == nil, let review, let index = review.selectedTab {
            review.showTab(index)
        }
    }

    /// Puts the tab on screen: its editor into the window, its file's name where names are shown.
    /// `leaving`: the tab shown until now is still there, and its place in the file is written down.
    private func show(_ index: Int, leaving: Bool = true) {
        guard docs.indices.contains(index) else { return }
        if leaving, docs.indices.contains(current), index != current { history.note(here) }
        if leaving, docs.indices.contains(current), docs[current].editor === root.editor { remember() }
        // Closing tabs can invalidate the old index. Restoring the toolbar in hideDiff reads doc.
        current = index
        hideDiff()
        if find?.isActive == true { find?.close() }
        let d = doc
        root.editor = d.editor
        find?.editor = d.editor
        if d.unread, let u = d.url {
            d.unread = false
            if (try? DocumentFile.snapshot(u)).map({ read(u, $0) }) != true {
                d.url = nil
                d.refused = u
                d.refusedReason = String(localized: .fileUnreadable)
            }
        }
        showNotice()
        tree?.select(d.shown)
        updateTitle()
        askGit(whole: false)
        checkDisk()
        window.makeFirstResponder(d.editor)
    }

    /// Closes a tab, asking about unsaved changes first. The last one leaves the window empty — the first screen, or
    /// "Select a file" beside a folder — and only ⌘W on that empty window closes it. False when the user cancels.
    @discardableResult
    private func close(tab index: Int) -> Bool {
        guard docs.indices.contains(index) else { return true }
        let d = docs[index]
        if d.editor.isDirty {
            show(index)
            guard confirmDiscard() else { return false }
        }
        defer { d.discard() }
        if docs.count == 1 {
            if d.vacant { window.close(); return true }   // nothing left in it but the window
            remember()
            let blank = Doc()
            wire(blank)
            docs = [blank]
            show(0, leaving: false)
            return true
        }
        let shown = doc
        if d === shown { remember() }
        docs.remove(at: index)
        if root.review != nil, d !== shown {
            // The document behind the diff is still there. Keep the review and its focus in place.
            if index < current { current -= 1 }
            updateTabs()
            return true
        }
        // A file from outside goes back to the tab it was opened from; any other tab to its neighbour.
        let back = d === shown ? d.cameFrom.flatMap { c in docs.firstIndex { $0 === c } } : nil
        show(back ?? (d === shown ? min(index, docs.count - 1) : docs.firstIndex { $0 === shown } ?? 0), leaving: false)
        return true
    }

    @objc func closeTab(_ sender: Any?) {
        if root.review != nil {
            if let index = review?.selectedTab { review?.closeTabs([index]) } else { endReview() }
        } else if review != nil { closeTabs([current]) }
        else { close(tab: current) }
    }
    @objc func selectTab1(_ sender: Any?) { selectTab(0) }
    @objc func selectTab2(_ sender: Any?) { selectTab(1) }
    @objc func selectTab3(_ sender: Any?) { selectTab(2) }
    @objc func selectTab4(_ sender: Any?) { selectTab(3) }
    @objc func selectTab5(_ sender: Any?) { selectTab(4) }
    @objc func selectTab6(_ sender: Any?) { selectTab(5) }
    @objc func selectTab7(_ sender: Any?) { selectTab(6) }
    @objc func selectTab8(_ sender: Any?) { selectTab(7) }
    @objc func selectTab9(_ sender: Any?) { selectTab(8) }
    @objc func selectLastTab(_ sender: Any?) { if tabCount > 1 { selectTab(tabCount - 1) } }
    @objc func nextTab(_ sender: Any?) { if tabCount > 1 { selectTab((activeTab + 1) % tabCount) } }
    @objc func previousTab(_ sender: Any?) { if tabCount > 1 { selectTab((activeTab + tabCount - 1) % tabCount) } }

    private func confirmDiscardAll() -> Bool {
        for d in docs where d.editor.isDirty {
            if let i = docs.firstIndex(where: { $0 === d }) { show(i) }
            guard confirmDiscard() else { return false }
        }
        return true
    }

    /// Install the bytes and their version together after successful decoding.
    /// `forced`: the encoding the user chose (Reopen with Encoding); otherwise it is told from the bytes.
    @discardableResult
    private func read(_ u: URL, _ snapshot: DocumentFile.Snapshot, as forced: FileEncoding? = nil) -> Bool {
        let data = snapshot.data
        let again = u == url && !editor.isUntouched   // a reload keeps its place by itself
        // A large file shows its first megabyte at once; the rest is read off the main thread.
        guard let (text, staged) = DocumentFile.first(of: data, as: forced, prefer: u == url ? doc.encoding : nil) else { return false }
        doc.htmlOptions = .init()
        url = u
        onDisk = snapshot.stamp; declined = nil
        root.move = nil
        doc.encoding = text.encoding
        editor.load(text.buffer, language: Language(url: u, lines: text.buffer.lines, bytes: data.count), partial: staged)
        editor.readOnly = !text.exact
        loading = nil; loadRequest += 1
        if staged { loadRest(of: u, data, as: forced) } else if !again { comeBack(to: u) }
        committed = nil
        return true
    }

    /// Reuse a live buffer reached through a symlink. Filter by the cached stamp
    /// before touching any existing path, and keep independently replaceable hard links separate.
    private func openTab(for url: URL) -> Int? {
        if let index = docs.firstIndex(where: { $0.url == url }) { return index }
        guard let stamp = Stamp(url), stamp.links == 1 else { return nil }
        return docs.firstIndex { d in
            guard d.onDisk == stamp, let path = d.url else { return false }
            return Stamp(path) == stamp
        }
    }

    /// Opens a file in the editor, or a folder in the sidebar. False when nothing was opened.
    @discardableResult
    private func open(_ u: URL, preview: Bool = false) -> Bool {
        endReview()
        let u = u.standardizedFileURL
        if isDirectory(u) { openFolder(u); return true }
        Trace.mark("open \(u.lastPathComponent)")
        // Already in a tab: that tab comes forward. Opened in earnest, it stops being a preview.
        if let i = openTab(for: u) {
            if !preview { docs[i].preview = false }
            if i != current { show(i) } else if refused != nil { refuse(nil) } else { updateTabs(); checkDisk() }
            return true
        }
        do {
            if SQLiteFile.recognizes(u) {
                refuse(u, because: String(localized: .fileNotText), database: true)
                return true
            }
            if ModelFile.binary(u) || FontFile.handles(u) || PictureSource.binary(u) {
                refuse(u, because: String(localized: .fileNotText))
                return true
            }
            let snapshot = try DocumentFile.snapshot(u)
            let data = snapshot.data
            if SQLiteFile.matches(data) {
                refuse(u, because: String(localized: .fileNotText), database: true)
                return true
            }
            guard FileEncoding.isText(data) else {   // zero bytes early on, and not UTF-16/32: not text
                refuse(u, because: String(localized: .fileNotText))
                return true
            }
            // A file being looked at from the tree takes over the preview tab; an untitled tab with nothing
            // in it is taken over by any file. Otherwise the file gets a new tab beside the current one.
            let outside = isOutside(u)
            let preview = preview && !outside
            let blank = url == nil && !editor.isDirty && editor.buffer.lines.count == 1 && editor.buffer.lines[0].isEmpty
            if !blank { history.note(here) }
            remember()
            // There is one preview tab at most: wherever it is, it is the one taken over.
            if preview, !blank, !doc.preview, let i = docs.firstIndex(where: { $0.preview && !$0.editor.isDirty }) { show(i, leaving: false) }
            if !(blank || (preview && doc.preview && !editor.isDirty)) {
                let d = Doc()
                wire(d)
                if outside { d.cameFrom = doc }
                docs.insert(d, at: current + 1)
                if find?.isActive == true { find?.close() }
                current += 1
                root.editor = d.editor
                find?.editor = d.editor
                if fontPreview != nil { find?.showFont(nil) }
                root.notice = nil
            }
            refuse(nil)
            doc.preview = preview
            read(u, snapshot)
            State.shared.note(file: u.path)
            if !outside { State.shared.lastFile = u.path }
            State.shared.tabs = docs.compactMap { $0.url?.path }
            State.shared.save()
            NSDocumentController.shared.noteNewRecentDocumentURL(u)
            tree?.select(u)
            updateTitle()
            askGit(whole: false)
            window.makeFirstResponder(editor)
            return true
        } catch {
            refuse(u, because: error.localizedDescription)
            return true
        }
    }

    /// Go to Declaration found the place: in this file the caret jumps there, another file is opened first.
    private func follow(_ target: Navigation.Target, from d: Doc) {
        guard d === doc else { return }
        let to = target.url.standardizedFileURL
        if to == url {
            if let line = target.line { editor.goTo(line: line + 1, column: target.column + 1) }
            return
        }
        guard open(to), url == to else { return }
        if let line = target.line { editor.goTo(line: line + 1, column: target.column + 1, record: false) }
    }

    // The window's own commands, not the editor's: they must work with the keyboard in the folder tree too,
    // which is where it is after a file has been picked there.
    @objc func navigateBack(_ sender: Any?) { travel(back: true) }
    @objc func navigateForward(_ sender: Any?) { travel(back: false) }

    private func travel(back: Bool) {
        endReview()
        history.travel(back: back, from: here) { place in
            if let file = place.url {
                guard FileManager.default.fileExists(atPath: file.path) else { return .missing }
                if file != url, !(open(file) && url == file) { return .cancelled }
            } else {
                guard let i = docs.firstIndex(where: { $0.id == place.documentID && $0.url == nil }) else { return .missing }
                if i != current { show(i) }
            }
            editor.goTo(line: place.pos.line + 1, column: place.pos.col + 1, record: false)
            return .opened
        }
    }

    /// Several places a name leads to, or the usages of a declaration: a list by the name to pick one from.
    private func choose(_ result: Navigation.Result, by rect: NSRect, from d: Doc) {
        guard d === doc else { return }
        choices.onPick = { [weak self, weak d] target in
            self?.choicePopover.close()
            if let d { self?.follow(target, from: d) }
        }
        choices.onCancel = { [weak self] in self?.choicePopover.close() }
        choices.show(result, root: folder ?? url.flatMap { Git.root(of: $0) })
        choicePopover.show(under: rect, of: d.editor)
        choices.focus()
    }

    /// False when the user cancels; otherwise the current text is saved or may be thrown away.
    private func confirmDiscard() -> Bool {
        guard editor.isDirty else { return true }
        if autosave(doc) { tree?.refresh(); refreshGit(); return true }   // nothing to ask: it is saved
        let (rect, view) = askPlace
        switch Popup.Question.choose(String(localized: .fileSaveQuestion(url?.lastPathComponent ?? String(localized: .fileUntitled))),
                                     detail: String(localized: .fileDiscardWarning),
                                     answers: [.init(String(localized: .actionSave)), .init(String(localized: .menuDiscard), destructive: true)], under: rect, of: view) {
        case 0: return save()
        case 1: editor.markSaved(); return true
        default: return false
        }
    }

    /// The watcher can still be waiting for an event when Save arrives.
    private func confirmReplacement(_ target: URL, current: Stamp?) -> Bool {
        var question = String(localized: current == nil ? .fileMissing(target.lastPathComponent) : .fileChanged(target.lastPathComponent))
        var warning = current == nil ? String(localized: .fileRecreateWarning) : String(localized: .fileOverwriteWarning)
        if let current, current.links > 1 {
            if current == onDisk { question = String(localized: .fileSaveQuestion(target.lastPathComponent)) }
            warning += "\n\n" + String(localized: .fileLinkWarning)
        }
        let (rect, view) = askPlace
        return Popup.Question.choose(question, detail: warning, answers: [.init(String(localized: current == nil ? .actionRecreate : .actionOverwrite), destructive: true)],
                                     under: rect, of: view) == 0
    }

    @discardableResult
    private func save(as newURL: URL? = nil) -> Bool {
        guard refused == nil else { NSSound.beep(); return false }   // a notice or a picture stands there: the document under it is not what is on screen
        guard loading == nil else { NSSound.beep(); return false }   // what is in the editor is not the whole file yet
        guard !editor.inexact, !editor.fileReadOnly || (newURL != nil && newURL != url) else { NSSound.beep(); return false }   // its text would not give the file's bytes back
        var target = newURL ?? url
        if target == nil {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = url?.lastPathComponent ?? String(localized: .fileDefaultName)
            guard panel.runModal() == .OK else { return false }
            target = panel.url
        }
        guard let target else { return false }
        guard editor.buffer.lines.fits(doc.encoding) else {
            // Typed characters the file's encoding has no bytes for: nothing is written lossily; UTF-8 holds them all.
            let (rect, view) = askPlace
            guard Popup.Question.choose(String(localized: .fileUnrepresentable(doc.encoding.name, target.lastPathComponent)), detail: String(localized: .fileConvertQuestion),
                                        answers: [.init(String(localized: .menuSaveInUTF8))], under: rect, of: view) == 0 else { return false }
            doc.encoding = .utf8
            return save(as: newURL)
        }
        let current = Stamp(target)
        if target == url, current == nil || current != onDisk || current?.links != 1 || onDisk?.verifiesContents(of: target) != true {
            let saving = doc, buffer = editor.buffer, edits = buffer.edits
            guard confirmReplacement(target, current: current), doc === saving, url == target,
                  editor.buffer === buffer, buffer.edits == edits else { return false }
        }
        do {
            let published = try DocumentFile.save(editor.buffer, as: doc.encoding, to: target, replacing: current)
            url = target
            onDisk = published; declined = nil
            editor.markSaved()
            remember()
            editor.setLanguage(Language(url: target, lines: editor.buffer.lines))
            NSDocumentController.shared.noteNewRecentDocumentURL(target)
            updateTitle()
            tree?.refresh()
            refreshGit()
            return true
        } catch {
            let (rect, view) = askPlace
            _ = Popup.Question.choose(String(localized: .fileNotSaved(target.lastPathComponent)), detail: error.localizedDescription,
                                      answers: [.init(String(localized: .actionOk))], cancel: nil, under: rect, of: view)
            return false
        }
    }

    @objc func newDocument(_ sender: Any?) {
        let d = Doc()
        d.created = true
        wire(d)
        if doc.vacant {   // where there was no document, this is the first
            docs[current] = d
            show(current, leaving: false)
            window.makeFirstResponder(d.editor)
        } else {
            docs.insert(d, at: current + 1)
            show(current + 1)
        }
    }

    @objc func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true   // a folder opens as a tree in the sidebar
        if panel.runModal() == .OK, let u = panel.url { open(u) }
    }

    @objc func openRecent(_ sender: NSMenuItem) {
        if let u = sender.representedObject as? URL { open(u) }
    }

    @objc func saveDocument(_ sender: Any?) { save() }

    /// Throws away unsaved changes (after asking) and reads the file again.
    @objc func revertDocument(_ sender: Any?) {
        guard let url else { return }
        if editor.isDirty {
            let (rect, view) = askPlace
            guard Popup.Question.choose(String(localized: .fileReloadQuestion(url.lastPathComponent)), detail: String(localized: .fileUnsavedWarning),
                                        answers: [.init(String(localized: .actionReload), destructive: true)], under: rect, of: view) == 0 else { return }
        }
        reload(url)
    }

    /// Reads the file again as `encoding` says: for a file Modest guessed wrong. Unsaved changes are asked about first.
    @objc func reopenEncoding(_ sender: NSMenuItem) {
        guard let i = sender.representedObject as? Int, FileEncoding.offered.indices.contains(i), let url else { return }
        let e = FileEncoding.offered[i]
        if editor.isDirty {
            let (rect, view) = askPlace
            guard Popup.Question.choose(String(localized: .fileReopenQuestion(url.lastPathComponent, e.name)), detail: String(localized: .fileUnsavedWarning),
                                        answers: [.init(String(localized: .actionReopen), destructive: true)], under: rect, of: view) == 0 else { return }
        }
        reload(url, as: e)
    }

    private func reload(_ url: URL, as encoding: FileEncoding? = nil) {
        guard let snapshot = try? DocumentFile.snapshot(url), read(url, snapshot, as: encoding) else {
            let (rect, view) = askPlace
            _ = Popup.Question.choose(String(localized: .fileUnreadable), detail: url.lastPathComponent,
                                      answers: [.init(String(localized: .actionOk))], cancel: nil, under: rect, of: view)
            return
        }
        updateTitle()
        refreshGit()
    }

    /// Writes the file in `encoding` from now on, at once, as IDEA's Convert does. Refused when some character
    /// has no bytes in it: nothing is converted lossily.
    @objc func convertEncoding(_ sender: NSMenuItem) {
        guard let i = sender.representedObject as? Int, FileEncoding.offered.indices.contains(i), !editor.readOnly else { return }
        let e = FileEncoding.offered[i]
        guard editor.buffer.lines.fits(e) else {
            let (rect, view) = askPlace
            _ = Popup.Question.choose(String(localized: .fileUnrepresentable(e.name, url?.lastPathComponent ?? String(localized: .fileFallback))),
                                      detail: String(localized: .fileKeepEncoding(doc.encoding.name)), answers: [.init(String(localized: .actionOk))], cancel: nil, under: rect, of: view)
            return
        }
        let was = doc.encoding
        doc.encoding = e
        if url != nil, !save() { doc.encoding = was }
        updateTitle()
    }

    @objc func revealInFinder(_ sender: Any?) {
        if let url = refused ?? url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    // MARK: Scopes

    /// The folders kept to come back to, the one open checked. Adding and removing is on a right click on the folder's name.
    /// Nothing on disk is looked at: a scope that has gone away says so when it is picked.
    private func fillScopes(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle: "", action: nil, keyEquivalent: "")   // a toolbar pull-down shows its first item as its title, not in the list
        let home = NSHomeDirectory(), scopes = State.shared.scopes ?? []
        if scopes.isEmpty {
            menu.addItem(withTitle: String(localized: .menuNoScopes), action: nil, keyEquivalent: "").isEnabled = false
        }
        // One line each: the whole path, the home folder as "~", as the tree's heading writes it.
        for path in scopes {
            let item = menu.addItem(withTitle: path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path,
                                    action: #selector(openScope(_:)), keyEquivalent: "")
            item.representedObject = URL(fileURLWithPath: path, isDirectory: true)
            item.state = path == folder?.path ? .on : .off
        }
    }

    /// Add to Scopes / Remove from Scopes, on a right click on the folder's name.
    @objc func toggleScope(_ sender: Any?) {
        guard let folder else { return }
        State.shared.toggleScope(folder.path)
        State.shared.save()
        refreshScopes()
    }

    /// The Scopes button and its menu follow the scopes and the open folder at once. The menu is kept filled: an empty one
    /// does not open from its toolbar button, so it would never get to fill itself as it opens.
    private func refreshScopes() {
        find?.hasScopes = !(State.shared.scopes ?? []).isEmpty   // no button over the sidebar until there is something in it
        if let menu = find?.scopesMenu { fillScopes(menu) }
    }

    @objc func openScope(_ sender: NSMenuItem) {
        guard let u = sender.representedObject as? URL else { return }
        if u.path != folder?.path || review != nil || commitHistory != nil { open(u) }
    }

    @objc func clearRecent(_ sender: Any?) {
        NSDocumentController.shared.clearRecentDocuments(nil)
        State.shared.files.removeAll()
        State.shared.folders.removeAll()
        State.shared.save()
        showNotice()   // the lists on the empty screen go too
    }

    /// Commands that need a file on disk are greyed out for an untitled document.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleSideBySide(_:)) {
            let enabled = root.review != nil && review?.canSplit == true
            item.state = enabled && review?.sideBySide == true ? .on : .off
            return enabled
        }
        if root.review != nil {
            switch item.action {
            case #selector(find(_:)), #selector(findNext(_:)), #selector(findPrevious(_:)),
                 #selector(toggleWords(_:)), #selector(toggleRegex(_:)), #selector(toggleMatchCase(_:)): return review?.image == nil
            case #selector(openScope(_:)), #selector(toggleScope(_:)),
                 #selector(toggleProjectFiles(_:)), #selector(toggleTreeGitMarks(_:)), #selector(toggleTreeCompactFolders(_:)),
                 #selector(showTreeDetail(_:)), #selector(nextTab(_:)), #selector(previousTab(_:)), #selector(selectLastTab(_:)): break
            case #selector(selectTab1(_:)), #selector(selectTab2(_:)), #selector(selectTab3(_:)),
                 #selector(selectTab4(_:)), #selector(selectTab5(_:)), #selector(selectTab6(_:)),
                 #selector(selectTab7(_:)), #selector(selectTab8(_:)), #selector(selectTab9(_:)),
                 #selector(closeTab(_:)), #selector(openDocument(_:)), #selector(openRecent(_:)),
                 #selector(showSettings(_:)), #selector(showAbout(_:)): return true
            default: return false
            }
        }
        switch item.action {
        case #selector(replace(_:)): return previewFindTarget == nil
        case #selector(toggleWords(_:)), #selector(toggleRegex(_:)): return html == nil || projectSearch.hasKeyboard
        case #selector(revertDocument(_:)): return url != nil && refused == nil
        case #selector(saveDocument(_:)), #selector(saveDocumentAs(_:)): return refused == nil && loading == nil && !doc.vacant
        case #selector(revealInFinder(_:)): return (refused ?? url) != nil
        case #selector(runFile(_:)): return runCommand != nil || !runTargets.isEmpty
        case #selector(reopenEncoding(_:)): return url != nil && refused == nil && loading == nil
        case #selector(convertEncoding(_:)): return refused == nil && loading == nil && !editor.readOnly
        case #selector(toggleScope(_:)):
            item.title = folder.map { State.shared.scopes?.contains($0.path) == true } == true ? String(localized: .menuRemoveFromScopes) : String(localized: .menuAddToScopes)
            return folder != nil
        case #selector(toggleProjectFiles(_:)): return split != nil
        case #selector(nextTab(_:)), #selector(previousTab(_:)), #selector(selectLastTab(_:)): return tabCount > 1
        case #selector(toggleSoftWrap(_:)): item.state = Settings.softWrap ? .on : .off; return true
        case #selector(toggleLineNumbers(_:)): item.state = Settings.lineNumbers ? .on : .off; return true
        case #selector(toggleInvisibles(_:)): item.state = Settings.showInvisibles ? .on : .off; return true
        case #selector(toggleMinimap(_:)): item.state = Settings.minimap ? .on : .off; return true
        case #selector(toggleStatusBar(_:)): item.state = Settings.statusBar ? .on : .off; return true
        case #selector(toggleRenderMarkdown(_:)): item.state = (doc.htmlMode ?? Settings.renderMarkdown) ? .on : .off; return offersRendering
        case #selector(toggleSyntaxErrors(_:)): item.state = Settings.syntaxErrors ? .on : .off; return true
        case #selector(toggleTreeGitMarks(_:)): item.state = Settings.treeGitMarks ? .on : .off; return true
        case #selector(toggleTreeHiddenFiles(_:)): item.state = Settings.treeHiddenFiles ? .on : .off; return true
        case #selector(toggleTreeIgnoredFiles(_:)): item.state = Settings.treeIgnoredFiles ? .on : .off; return true
        case #selector(toggleTreeCompactFolders(_:)): item.state = Settings.treeCompactFolders ? .on : .off; return true
        case #selector(showTreeDetail(_:)): item.state = item.representedObject as? String == Settings.treeDetail ? .on : .off; return true
        case #selector(showOutline(_:)): return editor.highlighter.language == .markdown
        case #selector(clearRecent(_:)): return !State.shared.files.isEmpty || !State.shared.folders.isEmpty
        default: return true
        }
    }

    @objc func saveDocumentAs(_ sender: Any?) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = url?.lastPathComponent ?? String(localized: .fileDefaultName)
        if panel.runModal() == .OK, let u = panel.url { save(as: u) }
    }

    // MARK: Menu

    @objc func showSettings(_ sender: Any?) { SettingsWindowController.shared.show() }

    /// The headings of a Markdown file as a tree, in a popover under the toolbar button.
    @objc func showOutline(_ sender: Any?) {
        guard editor.highlighter.language == .markdown, let item = find?.outlineItem else { NSSound.beep(); return }
        outline.show(MarkdownOutline.headings(editor.buffer.lines), caretLine: editor.caret.line)
        if !outlinePopover.isShown, let button = item.view { outlinePopover.show(under: button.bounds, of: button, trailing: true) }
    }

    @objc func goToLine(_ sender: Any?) {
        let now = sheet?.positionStatus.split(separator: " ").first.map(String.init) ?? "\(editor.caret.line + 1):\(editor.caret.col + 1)"
        let bounds = root.bounds, top = root.isFlipped ? bounds.minY + root.topInset : bounds.maxY - root.topInset
        guard let typed = Popup.Question.prompt(String(localized: .menuGoToLineColumn), value: now, confirm: String(localized: .actionGo),
                                                under: NSRect(x: bounds.minX, y: top, width: bounds.width, height: 0), of: root) else { return }
        let parts = typed.split(separator: ":").map { Int($0.trimmingCharacters(in: .whitespaces)) ?? 1 }
        if let sheet { sheet.goTo(line: parts.first ?? 1, column: parts.count > 1 ? parts[1] : 1); return }
        editor.goTo(line: parts.first ?? 1, column: parts.count > 1 ? parts[1] : 1)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if let item = menu.items.first(where: { $0.identifier?.rawValue == "htmlOptions" }) {
            item.submenu = root.review == nil ? html?.optionsMenu() : nil
            item.isHidden = item.submenu == nil
            return
        }
        if menu === find?.scopesMenu { fillScopes(menu); return }
        if menu === menus.reopenMenu || menu === menus.convertMenu { fillEncodings(menu, reopen: menu === menus.reopenMenu); return }
        guard menu === menus.recentMenu else { return }
        menu.removeAllItems()
        // Folders, then files, most recent first; what is no longer on disk is left out.
        let home = NSHomeDirectory()
        func add(_ path: String, symbol: String) {
            guard FileManager.default.fileExists(atPath: path) else { return }
            let u = URL(fileURLWithPath: path), parent = u.deletingLastPathComponent().path
            let item = menu.addItem(withTitle: u.lastPathComponent, action: #selector(openRecent(_:)), keyEquivalent: "")
            item.representedObject = u
            item.toolTip = path
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.subtitle = parent.hasPrefix(home) ? "~" + parent.dropFirst(home.count) : parent
        }
        for path in State.shared.folders.prefix(Limits.recentFolders) { add(path, symbol: "folder") }
        if !State.shared.folders.isEmpty && !State.shared.files.isEmpty { menu.addItem(.separator()) }
        for file in State.shared.files.prefix(Limits.menuFiles) { add(file.path, symbol: "doc.text") }
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: .menuClearMenu), action: #selector(clearRecent(_:)), keyEquivalent: "")
    }

    private var aboutPanel: AboutPanel?

    @objc func showAbout(_ sender: Any?) {
        if aboutPanel == nil { aboutPanel = AboutPanel.make() }
        aboutPanel?.makeKeyAndOrderFront(sender)
    }

    @objc private func buildMenu() {
        let bar = menus.build(delegate: self, keymap: .current)
        NSApp.windowsMenu = bar.windows
        NSApp.mainMenu = bar.main
    }
}

if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--model-worker" {
    ModelProcess.worker(file: CommandLine.arguments[2], directory: CommandLine.arguments[3])
    exit(0)
}

#if DEBUG
// Hosted unit tests use AppKit without opening or restoring user documents.
if NSClassFromString("XCTestCase") != nil { NSApplication.shared.run() }
#endif
Trace.mark("main")
Boot.start()
let app = NSApplication.shared
Settings.appearance.apply()
Trace.mark("NSApplication")
let delegate = AppDelegate()
app.delegate = delegate
// Drain launch-time drawables before AppKit starts its per-event autorelease pools.
autoreleasepool { delegate.showWindow() }
app.run()
