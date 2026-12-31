import AppKit
import Metal
import QuartzCore

/// One of several carets: its selection, and the column it keeps to on the way up and down.
private struct Caret {
    var anchor: Pos, head: Pos
    var goal: Int?
    var start: Pos { min(anchor, head) }
    var end: Pos { max(anchor, head) }

    /// A selection ending at column zero excludes that last line.
    var lines: ClosedRange<Int> {
        start.line...(end.col == 0 && end.line > start.line ? end.line - 1 : end.line)
    }
}

private struct Edit {
    var columnEdit: Sheet.ColumnEdit? = nil
    var start: Pos
    var removed: [UInt16], inserted: [UInt16]
    var removedEnd: Pos, insertedEnd: Pos
    var selBefore: (Pos, Pos), selAfter: (Pos, Pos)
    /// Edits made at several carets by one command share a number and are undone together. The first of
    /// them remembers all the carets as they were, the last as they came to be.
    var group = 0
    var caretsBefore: (main: Caret, others: [Caret])?, caretsAfter: (main: Caret, others: [Caret])?
}

/// The glyph replaces only the drawing of a unit. The buffer, syntax spans and visual columns stay intact.
enum InvisibleMarks {
    static func symbol(_ c: UInt16) -> UInt16? {
        switch c {
        case 9: return 0x2192                       // →
        case 32, 0x2000...0x200A, 0x205F, 0x3000: return 0x00B7   // ·
        case 0x00A0, 0x202F: return 0x00B0          // °
        case 0x200B...0x200F, 0x202A...0x202E, 0x2060, 0x2066...0x2069, 0xFEFF: return 0x00A6   // ¦
        case 0x2028, 0x2029: return 0x21B5          // ↵
        case 0...31: return 0x2400 + c
        case 127: return 0x2421
        default: return nil
        }
    }

    /// The end of a decoded prefix of a long line is not the end of the line.
    static func trailingStart(_ text: [UInt16], length: Int) -> Int {
        var i = text.count
        guard i == length else { return length }
        while i > 0, symbol(text[i - 1]) != nil { i -= 1 }
        return i
    }
}

/// The whole editor: text input, selection, undo and a Metal-drawn character grid. Draws only on demand.
final class EditorView: NSView, @MainActor NSTextInputClient {
    private enum Limits {
        static let minimapCacheRows = 50_000
        static let scrollbarMatchTicks = 2000
        static let enclosingFoldLines = 5000
        static let indentSampleLines = 3000
        static let navigationUnits = 2_000_000
        static let unwrappedColumns = 1_000_000_000
        static let minimumWrapColumns = 20
        static let diffLines = 300_000
        static let changePreviewLines = 100_000
        static let foldAllLines = 100_000
        static let indexedColorUnits = 4096
    }

    private(set) var buffer = TextBuffer()
    let highlighter = Highlighter()
    var onChange: (() -> Void)?
    var onCancel: (() -> Void)?          // Esc
    var onMatchesChange: (() -> Void)?
    var onMatchesShown: (() -> Void)?
    /// The colours of the text are known anew — a parse finished: for the page a Markdown file is shown as, whose code is coloured from here.
    var onHighlight: (() -> Void)?   // for what stands in the editor's place and paints the matches itself (a CSV table)

    private var selectionStack = [(Pos, Pos)]()             // what extendSelection grew from
    private var lastEdit: Pos?
    /// Git: the file as it is in HEAD and what differs from it, line by line (see LineDiff). With those the
    /// gutter shows changes since the last commit; without, nothing.
    private var baseline: TextLines?
    private var baselineMarks: [UInt8]?
    var unchangedFromHead: Bool { baselineMarks?.allSatisfy { $0 == 0 } == true }
    var onComparison: (() -> Void)?
    private var diffRequest = 0
    /// Syntax errors, as IDEA shows them: a red wave under each, a mark on the right edge, and the one at the
    /// caret spelled out. Found half a second after the typing stops; until then the line being typed shows none.
    private var syntaxErrors = [SyntaxError]()
    private var errorRequest = 0
    private var showErrors = Settings.syntaxErrors
    private var typingLine: Int?
    private(set) var errorStatus: String?
    var onErrorStatus: (() -> Void)?
    /// The caret or the selection moved, or carets came or went: the status bar's position (`positionStatus`).
    var onCaret: (() -> Void)?
    private var caretNoted: (anchor: Pos, head: Pos, others: Int)?
    /// Folded blocks: `head` stays on screen, the lines after it up to `last` are hidden.
    private var folds = [Fold]()
    private var foldEnds = [Int: Int]()   // per line, where its block ends (-1: it opens none); emptied by edits
    /// Go to Declaration. While ⌘ is down the name under the pointer is looked up off the main thread, and
    /// becomes a link — blue, underlined, a hand over it — once it is known where it leads.
    private var link: (line: Int, cols: Range<Int>, result: Navigation.Result)?
    private var linkAsked: (line: Int, cols: Range<Int>)?   // being looked up, or looked up in vain
    private var linkTicket: Navigation.Ticket?
    var navigationPlace: (() -> (file: URL?, folder: URL?))?   // the file in this editor and the folder in the sidebar
    var onNavigate: ((Navigation.Target) -> Void)?
    var onChoose: ((Navigation.Result, NSRect) -> Void)?       // several places: a list of them, by the name
    /// Back and Forward walk one history for the whole window, kept by its owner: the editor only says when
    /// the caret is about to jump away from a place.
    var onJump: ((Pos) -> Void)?
    private var gutterHover = ProcessInfo.processInfo.environment["MODEST_GUTTER_HOVER"] != nil   // (set for debug snapshots)
    private var reloadedMarks = false   // buffer.marks hold what a reload from disk brought in: keep them until a save
    private var indentUnit = 2, useTabs = false   // the file's own habit, see detectIndent
    private var indentText: [UInt16] { useTabs ? [9] : [UInt16](repeating: 32, count: indentUnit) }
    private var whitespace: Settings.Whitespace?
    private var showLineEndings = false
    private var softWrap = Settings.softWrap, showNumbers = Settings.lineNumbers, showMinimap = Settings.minimap
    /// Markdown is shown without its markup; a line with a caret in it is shown as written, to be edited.
    private var renderMarkdown = Settings.renderMarkdown
    private var rendered = [Int: MarkdownRender.Line](), unrendered = Set<Int>()   // per line, until the text changes
    private var rawLines = Set<Int>()        // the lines the carets are in
    private var renderKinds = [UInt8]()
    private var tableHidden = [Int: [Bool]]()   // what is left out of the rows of the tables laid out so far
    /// The colour written on a line, shown in the gutter where a block's chevron would be — a line that opens
    /// a block has no colour of its own to show. Found when the line is first drawn, forgotten when it changes.
    private var swatches = [Int: ColorLiteral.Found](), plainLines = Set<Int>()
    private var picking: (line: Int, group: Int)?   // the line whose colour the colour panel is changing
    /// Minimap: what each line looks like from afar — its runs of same-coloured characters — kept until an
    /// edit at or above the line.
    private struct MiniRun { var start: UInt16, length: UInt16, kind: UInt8 }
    private var miniRuns = [Int: [MiniRun]]()
    private var miniDrag = false
    // The scroll bar: the table that can stand in the editor's place has the same one (Scrolling.swift).
    private var bar = ScrollBar()
    private static let miniCols = 90
    private var miniUnit: Int { max(1, Int(scale)) }   // a character is one unit wide, a line two tall
    private var miniW: Int { showMinimap ? (EditorView.miniCols + 4) * miniUnit : 0 }
    private var textW: Int { viewW - miniW }           // the editor's width without the minimap
    private var wrapStore: WrapLayout?
    private var wrapDirty = true
    private let tables = TableLayout()   // Markdown tables are drawn with their columns lined up
    /// What separates the cells when the file is CSV or TSV (set by who knows the file's name): "rendered", it is a table (`Sheet`).
    var sheetPlace: Sheet.Place?
    var preparedSheet: Delimited.Records?
    var sheetSeparator: UInt16?
    var sheetQuote: UInt16? = 34
    private var sheetExtension: String?
    private(set) var sheetFormat: Delimited?
    private var snippet: SnippetPreview?
    private var sheetColors: Delimited.Colors?

    /// Detect once per file or format choice. Typing a delimiter must not silently switch dialects.
    func detectTableFormat(for url: URL?, force: Bool = false) {
        let ext = url?.pathExtension.lowercased()
        guard force || sheetExtension != ext else { return }
        sheetExtension = ext
        let detected = Delimited.separator(for: url, lines: buffer.lines, quote: sheetQuote)
        let format = detected.map { Delimited(sheetSeparator ?? $0, quote: sheetQuote) }
        guard sheetFormat != format else { return }
        sheetFormat = format
        sheetColors = format.map(Delimited.Colors.init)
        miniRuns.removeAll()
    }

    var sheetHasHeader = true   // the table's "first row is header", kept here: the table is made anew with every tab shown
    /// The file has a rendered look besides the written one: Markdown without its markup, CSV as a table.
    /// The file is a picture written as text (SVG): shown as the picture while rendering is on.
    var rendersPicture = false, rendersModel = false
    var hasRendering: Bool { highlighter.language == .markdown || sheetFormat != nil || rendersPicture || rendersModel }

    /// A change made from outside the text — a cell of the table: one step of undo, as if typed.
    /// Several changes made from outside as one: a single Undo takes them all back (a table's paste is a cell at a time).
    func asOneStep(_ body: () -> Void) {
        guard group == 0 else { body(); return }
        groups += 1; group = groups
        body()
        group = 0
    }

    /// Keep every buffer edit and undo record, but refresh search, caret and document observers once.
    private var batchingChanges = false

    func batchChanges(_ body: () -> Void) {
        guard !batchingChanges else { body(); return }
        let before = buffer.edits
        batchingChanges = true
        body()
        batchingChanges = false
        if buffer.edits != before { changed() }
    }

    func replace(_ a: Pos, _ b: Pos, with text: String, columnEdit: Sheet.ColumnEdit? = nil) {
        edit(buffer.clamp(a), buffer.clamp(b), Array(text.utf16), columnEdit: columnEdit)
        if !batchingChanges { redraw() }
    }
    private static let searchQueue = DispatchQueue(label: "modest.search", qos: .userInitiated)
    private var searchProgress: Progress?
    private var pendingDirection: Bool?
    var searching: Bool { searchProgress != nil }
    private var searcher: Searcher?
    private(set) var searchScope: (Pos, Pos)?
    private(set) var matches = [Match]()

    private var anchor = Pos(0, 0), head = Pos(0, 0)
    private var goalCol: Int?
    /// The carets besides the main one (anchor, head), as IDEA has them: ⌥-drag makes a column of them,
    /// ⌥⇧-click adds or removes one, ⌥⌥ held with ↑ or ↓ clones the caret, Esc leaves only the main one.
    private var others = [Caret]()
    private var inEach = false          // a command is being run at each caret in turn
    private var group = 0, groups = 0   // the number the edits of the command under way share; the last one given
    private var columnFrom: (row: Int, x: Int)?   // where a ⌥-drag began
    private var optionDown = 0.0, cloning = false  // ⌥ pressed twice and held: the arrows clone the caret
    private var wholeWords = false      // the occurrences being added began as the word at a caret: whole words only
    private var scrollX = 0, scrollY = 0   // pixels
    private var maxCols = 0
    private var marked: (line: Int, col: Int, len: Int)?

    private var undoStack = [Edit](), redoStack = [Edit]()
    private var coalesce = false
    /// nil when a new edit discarded the branch that contained the saved text.
    private var savedDepth: Int? = 0
    var isDirty: Bool { undoStack.count != savedDepth }

    private var atlas: GlyphAtlas!
    private var theme = Theme.ideaLight
    private var scale: CGFloat = 2
    private var inst = [Instance]()
    private var kinds = [UInt8](repeating: 0, count: 256)
    // The carets are layers over the text, not part of its frame: blinking then rebuilds no text and takes no
    // drawable — the system blinks them itself. (The one thing in the editor's place that is not ours to draw.)
    private var caretLayers = [CALayer]()
    private var caretFrames = [CGRect]()   // where the last frame put them, in points
    private var caretsShown = [CGRect]()   // where the layers are: a caret that moved starts its blink anew
    private var caretShape = Settings.Caret.bar
    private static let debugCaret = ProcessInfo.processInfo.environment["MODEST_CARET"] != nil

    private var metalLayer = CAMetalLayer()
    private var clearColor = MTLClearColor(red: 1, green: 1, blue: 1, alpha: 1)
    private var viewW = 0, viewH = 0   // drawable size, pixels
    /// How much of the view's top lies under the window's toolbar, in points. The text starts below it and
    /// scrolls up behind it: scrollY runs from -inset, where the first line sits just under the toolbar.
    var topInset: CGFloat = 0 {
        didSet {
            guard topInset != oldValue else { return }
            scrollY -= Int(((topInset - oldValue) * scale).rounded())   // the text stays where it is on screen
            window?.invalidateCursorRects(for: self)
            redraw()
        }
    }
    private var inset: Int { Int((topInset * scale).rounded()) }

    private(set) var patch: CommitDiff?
    private var pane: CommitDiff.Pane?
    private var paneBreaks: IndexSet?
    private weak var patchOriginal: EditorView?
    private weak var peer: EditorView?

    func showPane(_ side: CommitDiff.Pane, breaks: IndexSet, original: EditorView, peer: EditorView) {
        readOnly = true
        patch = original.patch
        patchOriginal = original
        pane = side
        paneBreaks = breaks
        let text = TextBuffer()
        text.lines = side.lines
        text.clearMarks()
        load(text, language: .plain)
        self.peer = peer
    }

    private func patchRow(_ line: Int) -> CommitDiff.Row? {
        guard let patch else { return nil }
        guard let pane else { return patch.rows.indices.contains(line) ? patch.rows[line] : nil }
        let index = Int(pane.indices[line])
        var row = index < 0 ? CommitDiff.Row(old: 0, new: 0, kind: 0) : patch.rows[index]
        row.breakBefore = paneBreaks?.contains(line) == true
        return row
    }

    func setPatchSelection(_ start: Pos, _ end: Pos, reveal: Bool = false) {
        anchor = buffer.clamp(start)
        head = buffer.clamp(end)
        others = []
        if reveal { scrollToCursor() }
        redraw()
    }

    func clearPaneSelection() { setPatchSelection(head, head) }

    func setPaneMatches(_ found: [Match]) {
        matches = found
        redraw()
    }

    private func syncPane(_ peer: EditorView, tracking: Bool) {
        guard scrollY != peer.scrollY || scrollX != peer.scrollX else { return }
        peer.scrollY = scrollY
        peer.scrollX = scrollX
        if tracking { peer.drawWithScreen() } else { peer.redraw() }
    }

    private var oldColors: CommitDiff.Colors?, newColors: CommitDiff.Colors?

    private func preparePatchColors() {
        guard patchOriginal == nil else { return }
        let redraw: () -> Void = { [weak self] in self?.redraw(); self?.onHighlight?() }
        oldColors = patch?.before.map { CommitDiff.Colors($0, redraw: redraw) }
        newColors = patch?.after.map { CommitDiff.Colors($0, redraw: redraw) }
    }

    func showPatch(_ patch: CommitDiff) {
        self.patch = patch
        preparePatchColors()
        let text = TextBuffer()
        text.lines = patch.lines
        text.clearMarks()
        load(text, language: .plain)
        redraw()
    }

    /// Set on an editor that only shows some lines of a text inside another view — what a change mark opens.
    /// No gutter, no caret, no bars, nothing to press: the lines, drawn as every editor draws them.
    private var excerpt: Range<Int>?

    /// The lines `range` of `lines`, coloured as the whole text is, `marks` tinted in them; sized to hold them.
    static func excerpt(of lines: TextLines, _ range: Range<Int>, language: Language, marks: [Int: [Range<Int>]], limit: CGFloat) -> EditorView {
        let view = EditorView()
        view.excerpt = range
        view.reloadStyle()
        let buffer = TextBuffer()
        buffer.lines = lines
        buffer.clearMarks()
        view.load(buffer, language: language)
        view.peekMarks = marks
        let cols = range.map { buffer.visualCol(Pos($0, lines[$0].count)) }.max() ?? 0
        let width = CGFloat(view.gutterW + (cols + 1) * view.atlas.cellW) / view.scale
        view.setFrameSize(NSSize(width: min(max(width, 150), limit), height: CGFloat(range.count * view.atlas.cellH) / view.scale))
        return view
    }

    override func hitTest(_ point: NSPoint) -> NSView? { excerpt == nil ? super.hitTest(point) : nil }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        buffer.columnMap = { [weak self] line in self?.columnMap(line) }
        highlighter.onChange = { [weak self] in
            guard let self else { return }
            onHighlight?()
            if highlighter.hasLightIndex { foldEnds.removeAll() }
            miniRuns.removeAll()
            findErrors(after: 0.2)
            redraw()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(reloadStyle), name: Settings.changed, object: nil)
        reloadStyle()
    }

    required init(coder: NSCoder) { fatalError() }

    // A bare CAMetalLayer instead of MTKView: MetalKit (and ModelIO behind it) is not worth loading at launch.
    override func makeBackingLayer() -> CALayer {
        EditorView.prepare(metalLayer)
        return metalLayer
    }

    // AppKit's display cycle never reaches a CAMetalLayer backing layer (marking the view dirty does
    // nothing), so redraws are scheduled here: at most one frame per run-loop turn.
    private var redrawScheduled = false

    @objc func redraw() {
        guard !suspended else { return }
        revealCaret()
        noteErrorStatus()
        noteCaret()
        if let peer { syncPane(peer, tracking: false) }
        if frameLink?.isPaused == false { drawWithScreen(); return }   // gliding: the screen's next refresh draws it
        guard !redrawScheduled else { return }
        redrawScheduled = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.redrawScheduled else { return }
                self.redrawScheduled = false
                self.drawFrame()
            }
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        // AppKit sets the same size again on many layout passes. A frame presented with the transaction right
        // after an ordinary one waits a whole second for its drawable, so only a real change draws one.
        let same = newSize == frame.size
        let resizing = viewW > 0 && viewH > 0
        super.setFrameSize(newSize)
        guard !same || viewW == 0 else { return }
        resizeDrawable()
        // Before the window is ordered front its layout still has a temporary size and buffer.
        if resizing, window?.isVisible == true { drawFrame() }
    }

    private func resizeDrawable() {
        viewW = Int((bounds.width * scale).rounded())
        viewH = Int((bounds.height * scale).rounded())
        wrapDirty = true   // the wrap width follows the view
        metalLayer.contentsScale = scale
        let drawable = !isHidden && viewW > 0 && viewH > 0
        metalLayer.drawableSize = drawable ? CGSize(width: viewW, height: viewH) : CGSize(width: 1, height: 1)
        redraw()
    }

    // Hidden — no file is open and the window says so in the editor's place — it holds no drawables either:
    // at this size they are two buffers of the whole window, 33 MB on a Retina screen.
    static func prepare(_ layer: CAMetalLayer) {
        layer.device = GPU.device
        layer.pixelFormat = .bgra8Unorm
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
    }

    /// A layer keeps the drawables it has handed out whatever size it is told to be afterwards; only a layer
    /// that is gone gives them back. So the hidden editor gets a new one, with nothing drawn into it yet.
    override func viewDidHide() {
        super.viewDidHide()
        closePeek()
        stopBlinking()
        dropDrawables()
    }

    private func dropDrawables() {
        let fresh = CAMetalLayer()
        EditorView.prepare(fresh)
        fresh.contentsScale = scale
        fresh.drawableSize = CGSize(width: 1, height: 1)
        fresh.frame = metalLayer.frame
        metalLayer = fresh
        layer = fresh
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        guard viewW > 0, viewH > 0 else { return }
        metalLayer.drawableSize = CGSize(width: viewW, height: viewH)
        redraw()
    }

    /// The buffer holds only the start of a large file; the rest is on its way (see finishLoading). Until
    /// then the text can be read and scrolled but not changed, and nothing is said about its syntax.
    private(set) var isLoading = false
    /// The file's bytes would not come back the same from this text (not valid in the encoding it was read in):
    /// it can be read and searched, not changed, so nothing can ever write the damaged version.
    var inexact = false
    var fileReadOnly = false
    var readOnly: Bool {
        get { inexact || fileReadOnly }
        set { inexact = newValue }
    }

    var tracksDisk = false
    private(set) var mergeBase: TextLines?
    private func rememberBase() {
        if !isDirty && tracksDisk && !buffer.lines.indexed && buffer.lines.count < Limits.diffLines {
            mergeBase = buffer.lines
        }
    }
    private var reloading = false   // (a change from disk is taken even so)
    /// Nothing has been moved since the file was shown: the caret and the view are where load left them.
    var isUntouched: Bool { anchor == Pos(0, 0) && head == anchor && scrollY <= 0 && scrollX == 0 }

    /// The whole of a file whose start was shown first: takes the text's place under the caret and the view,
    /// which stay where the reader has put them meanwhile.
    func finishLoading(_ b: TextBuffer, language: Language) {
        let (a, h, x, y) = (anchor, head, scrollX, scrollY)
        load(b, language: language)
        anchor = buffer.clamp(a); head = buffer.clamp(h)
        scrollX = x; scrollY = y
        redraw()
    }

    func loadPreview(_ preview: SnippetPreview) {
        load(TextBuffer(string: preview.text), language: .plain)
        readOnly = true
        snippet = preview
    }

    func load(_ b: TextBuffer, language: Language, partial: Bool = false, prepared: SyntaxTree.Preparation? = nil) {
        isLoading = partial
        buffer.columnMap = nil
        buffer = b
        sheetExtension = nil; sheetSeparator = nil; sheetQuote = 34
        snippet = nil
        sheetFormat = nil; sheetColors = nil
        sheetHasHeader = true; sheetPlace = nil; preparedSheet = nil
        spanUnits = nil
        linkTicket?.cancelled = true; linkTicket = nil; linkAsked = nil; link = nil
        tables.invalidate()
        forgetRendered()
        wrapDirty = true
        buffer.columnMap = { [weak self] line in self?.columnMap(line) }
        highlighter.setLanguage(language, lines: b.lines, partial: partial, prepared: prepared)
        miniRuns.removeAll()
        baseline = nil; baselineMarks = nil; diffRequest += 1
        syntaxErrors = []; typingLine = nil
        folds = []; foldEnds.removeAll()
        flashed = nil
        foldDefaults()
        findErrors(after: 0)
        anchor = Pos(0, 0); head = anchor; goalCol = nil; marked = nil
        others = []
        scrollX = 0; scrollY = -inset; maxCols = 0
        undoStack.removeAll(); redoStack.removeAll()
        savedDepth = 0; coalesce = false; mergeBase = nil
        searchScope = nil
        selectionStack.removeAll(); lastEdit = nil
        detectIndent()
        refreshMatches()
    }

    /// Only for a closed tab. Its callbacks refer to a document that may already be gone
    /// when a queued redraw runs.
    func discard() {
        onSuspend = nil
        onComparison = nil
        onChange = nil; onMatchesChange = nil; onErrorStatus = nil; onCaret = nil
        navigationPlace = nil; onNavigate = nil; onChoose = nil; onJump = nil
        searcher = nil
        wrapStore = nil
        kinds = []; renderKinds = []
        load(TextBuffer(), language: .plain)
    }

    /// The file got another name (Save As): its language may have changed with it.
    func setLanguage(_ language: Language) {
        if language != highlighter.language {
            folds.removeAll()
            foldEnds.removeAll()
        }
        highlighter.setLanguage(language, lines: buffer.lines)
        miniRuns.removeAll()
        findErrors(after: 0)
        detectIndent()
        tables.invalidate()
        forgetRendered()
        wrapDirty = true
        redraw()
    }

    /// Where the caret is and which line is first on screen, to come back to.
    var place: (line: Int, column: Int, top: Int) { (head.line, head.col, lineAt(row: max(0, (scrollY + inset) / max(1, atlas.cellH))).line) }

    func restore(line: Int, column: Int, top: Int) {
        let p = buffer.clamp(Pos(min(max(line, 0), buffer.lines.count - 1), max(column, 0)))
        anchor = p; head = p; goalCol = nil
        others = []
        scrollY = rowTop(min(max(top, 0), buffer.lines.count - 1)) * atlas.cellH - inset
        redraw()
    }

    func markSaved() {
        coalesce = false   // further typing must not change the saved undo entry
        savedDepth = undoStack.count
        mergeBase = nil
        reloadedMarks = false
        buffer.clearMarks()
        redraw()
    }

    /// The file changed on disk: takes its text as one undoable edit of the lines that differ, leaving the
    /// caret and the view on the text they were on. A merge keeps the disk version as its base. Lines that
    /// came in stay marked as changed. False when the text is the same.
    @discardableResult
    func reload(_ new: TextLines, crlf: Bool, diskBase: TextLines? = nil) -> Bool {
        let old = buffer.lines
        let shorter = min(old.count, new.count)
        var p = 0, s = 0
        while p < shorter && old[p] == new[p] { p += 1 }
        while s < shorter - p && old[old.count - 1 - s] == new[new.count - 1 - s] { s += 1 }
        let oldEnd = old.count - s, newEnd = new.count - s   // lines p..<oldEnd become p..<newEnd
        buffer.crlf = crlf
        guard p < oldEnd || p < newEnd else {
            if let diskBase {
                if diskBase != mergeBase { savedDepth = nil }
                mergeBase = diskBase
            } else if isDirty { markSaved() }
            return false
        }
        var text = [UInt16]()
        for i in p..<newEnd {
            if i > p { text.append(10) }
            text += new[i]
        }
        let a: Pos, b: Pos
        if p < oldEnd && p < newEnd {
            (a, b) = (Pos(p, 0), Pos(oldEnd - 1, old[oldEnd - 1].count))
        } else if p < newEnd {   // lines came in
            if p < old.count { (a, b) = (Pos(p, 0), Pos(p, 0)); text.append(10) }
            else { a = Pos(old.count - 1, old[old.count - 1].count); b = a; text.insert(10, at: 0) }
        } else if oldEnd < old.count {   // lines went
            (a, b) = (Pos(p, 0), Pos(oldEnd, 0))
        } else {
            (a, b) = (Pos(p - 1, old[p - 1].count), Pos(old.count - 1, old[old.count - 1].count))
        }
        // The buffer takes one edit, first changed line to last; the caret, the view and the marks follow
        // the finer picture: which lines within it really differ.
        let hunks = old.count < Limits.diffLines && new.count < Limits.diffLines ? LineDiff.hunks(old: old, new: new) : [LineDiff.Hunk(old: p..<oldEnd, new: p..<newEnd)]
        func moved(_ pos: Pos) -> Pos {
            let line = min(LineDiff.follow(pos.line, hunks), new.count - 1)
            return hunks.contains { $0.old.contains(pos.line) } ? Pos(line, 0) : Pos(line, pos.col)
        }
        let a0 = moved(anchor), h0 = moved(head)
        let ch = atlas.cellH, top = lineAt(row: max(0, (scrollY + inset) / ch)), inside = scrollY - rowTop(top.line) * ch
        unmarkText()
        reloading = true
        edit(a, b, text)
        reloading = false
        anchor = buffer.clamp(a0); head = buffer.clamp(h0)
        undoStack[undoStack.count - 1].selAfter = (anchor, head)
        selectionStack.removeAll()
        scrollY = rowTop(moved(Pos(top.line, 0)).line) * ch + inside
        savedDepth = diskBase == nil ? undoStack.count : nil
        mergeBase = diskBase
        reloadedMarks = true
        if hunks.count > 1 || old.count < Limits.diffLines { buffer.setMarks(LineDiff.marks(old: old, new: new)) }
        redraw()
        onChange?()
        return true
    }

    // MARK: Style

    private static var sharedAtlas: GlyphAtlas?

    /// The one atlas of every Metal view — each tab's editor, the table a CSV file is shown as — for the font chosen.
    static func atlas(scale: CGFloat, theme: Theme) -> GlyphAtlas {
        let key = AtlasKey.current(scale: scale)
        if sharedAtlas?.matches(key, theme: theme) != true {
            let prepared = Boot.takeAtlas()
            sharedAtlas = prepared?.matches(key, theme: theme) == true ? prepared : GlyphAtlas(key: key, theme: theme, device: GPU.device)
        }
        return sharedAtlas!
    }

    @objc private func reloadStyle() {
        scale = window?.backingScaleFactor ?? Boot.scale
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        theme = Theme.named(Settings.themeFamily, dark: dark)
        softWrap = Settings.softWrap && excerpt == nil
        caretShape = Settings.caret
        caretsShown = []   // (another shape or colour: the layers are set again)
        showNumbers = Settings.lineNumbers && excerpt == nil
        whitespace = Settings.showInvisibles && excerpt == nil ? Settings.whitespace : nil
        showLineEndings = whitespace != nil && Settings.showLineEndings
        showMinimap = Settings.minimap && excerpt == nil && patch == nil
        if excerpt != nil { renderMarkdown = false; showErrors = false } else
        if renderMarkdown != Settings.renderMarkdown { renderMarkdown = Settings.renderMarkdown; tables.invalidate(); forgetRendered(); wrapDirty = true }
        if excerpt == nil, showErrors != Settings.syntaxErrors { showErrors = Settings.syntaxErrors; findErrors(after: 0) }
        window?.invalidateCursorRects(for: self)
        atlas = EditorView.atlas(scale: scale, theme: theme)
        // An excerpt stands on a wash of the change colour, as the lines it shows are those of a change.
        let c = excerpt == nil ? theme.background : (theme.background.blended(withFraction: 0.10, of: NSColor(packed: theme.modified).usingColorSpace(.sRGB)!) ?? theme.background)
        clearColor = MTLClearColor(red: c.redComponent, green: c.greenComponent, blue: c.blueComponent, alpha: 1)
        // The search preview shares a panel with a transparent margin around its shadow.
        if excerpt == nil, let window, !(window is NSPanel) { window.backgroundColor = c }
        resizeDrawable()
    }

    override func viewDidChangeEffectiveAppearance() { reloadStyle() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); reloadStyle() }

    var onSuspend: (() -> Void)?
    private var suspended = false
    private var attachment = 0

    /// Keep edits, undo, folds, selection and scroll position. Everything here can be rebuilt.
    func suspendIfDetached() {
        guard window == nil, excerpt == nil, !isLoading else { return }
        suspended = true
        errorRequest += 1; diffRequest += 1
        linkTicket?.cancelled = true
        highlighter.suspend()
        oldColors = nil; newColors = nil
        baseline = nil; baselineMarks = nil; syntaxErrors = []
        miniRuns = [:]; foldEnds = [:]; wrapStore = nil; wrapDirty = true
        tables.invalidate(); forgetRendered()
        kinds = []; renderKinds = []; inst = []
        buffer.suspend()
        onSuspend?()
        Trace.mark("tab suspended")
    }

    private static let focusEvents = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                                      NSWindow.didChangeOcclusionStateNotification]

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let window {
            for name in Self.focusEvents { NotificationCenter.default.removeObserver(self, name: name, object: window) }
        }
        stopBlinking()
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // A tab that is not on screen holds no drawables: a tab switch takes the editor out of the window, it is not
        // hidden, and a full-size drawable or two per tab kept behind came to some 20 MB each.
        attachment += 1
        guard let window else {
            dropDrawables()
            let ticket = attachment
            // Clear large files immediately. Keep small tabs warm through a quick switch back.
            DispatchQueue.main.asyncAfter(deadline: .now() + (buffer.lines.indexed ? 0 : 2)) { [weak self] in
                guard let self, self.attachment == ticket else { return }
                self.suspendIfDetached()
            }
            return
        }
        if suspended {
            suspended = false
            if patch != nil { preparePatchColors() }
            highlighter.setLanguage(highlighter.language, lines: buffer.lines, partial: isLoading)
            findErrors(after: 0)
            Trace.mark("tab resumed")
        }
        if !isHidden, viewW > 0, viewH > 0 { metalLayer.drawableSize = CGSize(width: viewW, height: viewH) }
        reloadStyle()
        for name in Self.focusEvents {
            NotificationCenter.default.addObserver(self, selector: #selector(focusChanged), name: name, object: window)
        }
    }

    @objc private func focusChanged(_ event: Notification) {
        if event.name == NSWindow.didChangeOcclusionStateNotification {
            guard window?.isKeyWindow == true else { return }
            if window?.occlusionState.contains(.visible) != true { stopBlinking(); return }
        }
        stopBlinking()
        redraw()
    }

    private func stopBlinking() {
        for layer in caretLayers { layer.removeFromSuperlayer() }
        caretsShown = []
    }

    /// The blink: there, then not, half a second each — the system's to run, with no timer of ours.
    /// (A fade in and out was tried and taken out: it read worse than the plain blink.)
    private static func blink() -> CAKeyframeAnimation {
        let a = CAKeyframeAnimation(keyPath: "opacity")
        a.values = [1, 0, 1]
        a.keyTimes = [0, 0.5, 1]
        a.calculationMode = .discrete
        a.duration = 1.06
        a.repeatCount = .infinity
        return a
    }

    // Blinking should not rebuild the text or acquire another drawable.
    private func updateCaret() {
        guard let window, window.isKeyWindow, window.firstResponder === self,
              window.occlusionState.contains(.visible), marked == nil, !isHidden, !caretFrames.isEmpty else { stopBlinking(); return }
        guard caretFrames != caretsShown || caretLayers.first?.superlayer !== metalLayer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        while caretLayers.count < caretFrames.count { caretLayers.append(CALayer()) }
        // A block lies over its character: see-through, so the character is read under it.
        let color = NSColor(packed: theme.cursor).withAlphaComponent(caretShape == .block ? 0.4 : 1).cgColor, blink = Self.blink()
        for (i, layer) in caretLayers.enumerated() {
            guard i < caretFrames.count else { layer.removeFromSuperlayer(); continue }
            if layer.superlayer !== metalLayer { metalLayer.addSublayer(layer) }
            layer.backgroundColor = color
            layer.frame = caretFrames[i]
            layer.add(blink, forKey: "blink")   // (again for all of them: they blink as one, and a caret just moved is there to be seen)
        }
        CATransaction.commit()
        caretsShown = caretFrames
    }

    // MARK: Geometry (pixels)

    /// Without line numbers the gutter is one cell: room for the change marks.
    // The gutter, as IDEA lays it out: line numbers, a column for the fold chevrons, the change mark, then a
    // hairline with half a cell of air before the text.
    private var gutterDigits: Int { showNumbers ? max(3, String(buffer.lines.count).count) : 0 }
    private var gutterPad: Int { showNumbers ? Int(4 * scale) : 0 }   // a little air before the numbers, on top of their half cell
    private var gutterW: Int {
        if let patch { return gutterPad + (patch.digits + 2) * (pane == nil ? 2 : 1) * atlas.cellW }
        return excerpt != nil ? Int(8 * scale) : gutterPad + (gutterDigits + 5) * atlas.cellW
    }
    private var foldX: Int { gutterPad + (gutterDigits + 2) * atlas.cellW }     // the chevrons' middle
    private var gutterRule: Int { gutterW - atlas.cellW / 2 }
    private var selection: (Pos, Pos) { anchor < head ? (anchor, head) : (head, anchor) }

    // Screen rows. With soft wrap off a row is a line; with it on, WrapLayout says which rows a line takes.

    private var wrapColumns: Int {
        let width = peer.map { min(textW, $0.textW) } ?? textW
        return softWrap ? max(Limits.minimumWrapColumns, (width - gutterW) / atlas.cellW - 1) : Limits.unwrappedColumns
    }

    private var wrap: WrapLayout? {
        guard softWrap || !folds.isEmpty else { return nil }
        if wrapDirty || wrapStore == nil || (peer != nil && wrapStore?.cols != wrapColumns) {
            let cols = wrapColumns
            var hidden: [Bool]?
            if !folds.isEmpty {
                var h = [Bool](repeating: false, count: buffer.lines.count)
                for f in folds where f.head + 1 <= min(f.last, h.count - 1) { for i in (f.head + 1)...min(f.last, h.count - 1) { h[i] = true } }
                hidden = h
            }
            wrapStore = WrapLayout(lines: buffer.lines, cols: cols, hidden: hidden, alongside: peer?.buffer.lines) { self.columnMap($0) }
            wrapDirty = false
        }
        return wrapStore
    }

    private var totalRows: Int { wrap?.totalRows ?? buffer.lines.count }
    private func rowTop(_ line: Int) -> Int { wrap?.rowTop(line) ?? line }

    private func lineAt(row: Int) -> (line: Int, sub: Int) {
        wrap?.lineAt(row: row) ?? (row, 0)
    }

    /// The screen row a position is on and its cell within that row.
    private func rowOf(_ p: Pos) -> (row: Int, x: Int) {
        let v = buffer.visualCol(p)
        guard let wrap, let starts = wrap.starts(p.line) else { return (rowTop(p.line), v) }
        var k = 0
        while k + 1 < starts.count && v >= Int(starts[k + 1]) { k += 1 }
        return (wrap.rowTop(p.line) + k, v - Int(starts[k]))
    }

    private func pos(row: Int, x: Int) -> Pos {
        let (line, sub) = lineAt(row: row)
        guard let starts = wrap?.starts(line) else { return Pos(line, buffer.col(line: line, visual: x)) }
        guard sub < starts.count else { return Pos(line, buffer.lines.length(line)) }
        var v = Int(starts[sub]) + x
        if sub + 1 < starts.count { v = min(v, Int(starts[sub + 1]) - 1) }   // stay on this row
        return Pos(line, buffer.col(line: line, visual: v))
    }

    private func clampScroll() {
        let ch = atlas.cellH, cw = atlas.cellW
        scrollY = min(max(scrollY, -inset), max(-inset, totalRows * ch + 4 * ch - viewH))
        scrollX = softWrap ? 0 : min(max(scrollX, 0), max(0, (max(maxCols, peer?.maxCols ?? 0) + 4) * cw + gutterW - textW))
    }

    private func scrollToCursor() {
        let ch = atlas.cellH, cw = atlas.cellW
        let (row, v) = rowOf(head)
        let y = row * ch
        if y < scrollY + inset { scrollY = y - inset } else if y + ch > scrollY + viewH { scrollY = y + ch - viewH }
        guard !softWrap else { return }
        maxCols = max(maxCols, v)
        let x = v * cw, w = textW - gutterW
        if x < scrollX { scrollX = max(0, x - 4 * cw) } else if x + cw > scrollX + w { scrollX = x + 4 * cw - w }
    }

    private func pos(for event: NSEvent) -> Pos {
        let p = convert(event.locationInWindow, from: nil)
        let row = min(max((Int(p.y * scale) + scrollY) / atlas.cellH, 0), totalRows - 1)
        let x = Double(Int(p.x * scale) - gutterW + scrollX) / Double(atlas.cellW)
        return pos(row: row, x: max(0, Int(x.rounded())))
    }

    // MARK: Drawing

    /// Every frame is presented with the current CATransaction, so it lands together with whatever else
    /// changed in the window (a resize, the sidebar). Mixing the two ways of presenting is not an option:
    /// a frame presented with the transaction right after one presented on its own waits a full second
    /// for its drawable.
    func drawFrame() {
        guard viewW > 0, viewH > 0, window != nil, !isHidden else { return }
        metalLayer.presentsWithTransaction = true
        let t0 = DispatchTime.now().uptimeNanoseconds
        guard let drawable = metalLayer.nextDrawable() else { return }
        redrawScheduled = false   // An immediate launch or resize draw covers pending updates.
        Trace.mark("frame, \(buffer.lines.count) lines, drawable waited \((DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000) ms, y \(scrollY)")
        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = drawable.texture
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].storeAction = .store
        rpd.colorAttachments[0].clearColor = clearColor
        let cb = render(rpd, onScreen: true)
        updateCaret()
        cb.commit()
        cb.waitUntilScheduled()
        drawable.present()
    }

    private func render(_ rpd: MTLRenderPassDescriptor, onScreen: Bool = false) -> MTLCommandBuffer {
        build(onScreen: onScreen)
        atlas.retryIfNeeded { build(onScreen: onScreen) }
        return GPU.pass(inst, rpd, width: viewW, height: viewH, atlas: atlas)
    }

    /// Debug: the current frame rendered offscreen (MODEST_SNAPSHOT=<png path> writes it and quits).
    func snapshot() -> CGImage? {
        let w = viewW, h = viewH
        guard w > 0, h > 0 else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        d.usage = .renderTarget
        d.storageMode = .shared
        let tex = GPU.device.makeTexture(descriptor: d)!
        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = tex
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].clearColor = clearColor
        let cb = render(rpd)
        cb.commit()
        cb.waitUntilCompleted()
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        tex.getBytes(&pixels, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        return CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info)?.makeImage()
    }

    @inline(__always) private func rect(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ color: UInt32) {
        inst.append(Instance(x: Float(x), y: Float(y), w: Float(w), h: Float(h), u: -1, v: 0, color: color))
    }

    private func roundedFill(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ color: UInt32) -> [Instance] {
        Modest.roundedFill(x, y, w, h, color, scale: scale)   // (shared with the table: Scrolling.swift)
    }

    /// A filled box with round corners that are smoothed: still only rectangles, but each pixel on the arc is its
    /// own, as see-through as the arc leaves it. For the few small shapes where the steps of `roundedFill` show.
    private func smoothFill(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ radius: Int, _ color: UInt32) {
        inst.append(contentsOf: Modest.smoothFill(x, y, w, h, radius, color))   // (shared with the page: Scrolling.swift)
    }

    @inline(__always) private func glyph(_ x: Int, _ y: Int, _ c: UInt16, _ lo: UInt16 = 0, _ color: UInt32, _ style: UInt8 = 0) {
        let s = atlas.slot(c, lo, style: style)
        // A picture keeps its own colours; of the text's it takes only how see-through it is.
        inst.append(Instance(x: Float(x), y: Float(y), w: Float(lo == 0 && !isWideUnit(c) ? atlas.cellW : atlas.cellW * 2), h: Float(atlas.cellH),
                             u: s.u, v: s.v, color: s.picture ? 0xFFFF_FFFF : color, pad: s.picture ? 1 : 0))
    }

    private func build(onScreen: Bool = false) {
        if onScreen { caretFrames.removeAll(keepingCapacity: true) }
        inst.removeAll(keepingCapacity: true)
        // Restoring the sidebar can briefly leave the entire editor behind the toolbar.
        // Wait for the next layout before clamping scroll or computing visible line ranges.
        guard viewH > inset else { return }
        if let excerpt { scrollY = excerpt.lowerBound * atlas.cellH; scrollX = 0 }   // (no wrapping, no folds: a row is a line)
        placePeek()
        caretLinesMoved()
        clampScroll()
        let W = textW, H = viewH, cw = atlas.cellW, ch = atlas.cellH
        let lines = buffer.lines
        let gutter = gutterW
        let wrap = self.wrap
        let firstRow = max(0, scrollY / ch), lastRow = min(totalRows - 1, (scrollY + H) / ch)
        guard firstRow <= lastRow else { return }
        let first = lineAt(row: firstRow).line, last = lineAt(row: lastRow).line
        let (s, e) = selection
        // (Debug: a snapshot is of a window in the background, with no caret to show; MODEST_CARET draws it anyway.)
        let focused = window?.isKeyWindow == true && window?.firstResponder === self || !onScreen && Self.debugCaret
        let x0 = gutter - scrollX
        // Translucent, so the current-line and selection fills under it still show.
        let tint = theme.fg & 0x00FF_FFFF | 0x0E00_0000
        let markColor = theme.fg & 0x00FF_FFFF | 0x7800_0000
        let whitespace = self.whitespace

        // The bracket next to the caret and its partner, and a guide down the block between them.
        var pair: (Pos, Pos)?
        guideSummary = ""
        // In XML and HTML it is the tag the caret is in and its partner: both names are marked, the guide runs between
        // them. Looked for first — a tag's own "<" and ">" are brackets too, and would be taken for the pair.
        var pairEnds: (Pos, Pos)?
        if s == e, highlighter.language.hasBlocks, lines.length(head.line) <= Limits.indexedColorUnits {
            for col in [head.col, head.col - 1] where col >= 0 && pair == nil {
                if let tags = highlighter.tagPair(at: Pos(head.line, col), lines) { pair = (tags.open.0, tags.close.0); pairEnds = (tags.open.1, tags.close.1) }
            }
        }
        // Inline JSON pairs require a row scan. Keep giant records out of the frame loop.
        if pair == nil, s == e && (highlighter.language != .light(.json) || lines.length(head.line) <= Limits.indexedColorUnits) {
            for col in [head.col, head.col - 1] where col >= 0 && pair == nil { pair = highlighter.bracketPair(at: Pos(head.line, col), lines) }
        }
        pairSummary = pair.map { "\($0.0.line + 1):\($0.0.col + 1)" + (pairEnds.map { e in "-\(e.0.col + 1)" } ?? "") + " \($0.1.line + 1):\($0.1.col + 1)" + (pairEnds.map { e in "-\(e.1.col + 1)" } ?? "") } ?? ""
        func guide(_ column: Int, from first: Int, through last: Int) {
            let top = max(0, rowTop(first) * ch - scrollY), bottom = min(H, (rowTop(last) + (wrap?.rows(last) ?? 1)) * ch - scrollY)
            guard last >= first, bottom > top, x0 + column * cw >= gutter else { return }
            rect(x0 + column * cw, top, max(1, Int(scale)), bottom - top, theme.guide)
            guideSummary = "lines \(first + 1)...\(last + 1) column \(column + 1)"
        }
        if let (open, close) = pair {
            if close.line > open.line + 1 {
                guide(min(buffer.visualCol(Pos(open.line, indentWidth(lines[open.line]))), buffer.visualCol(Pos(close.line, indentWidth(lines[close.line])))),
                      from: open.line + 1, through: close.line - 1)
            }
        } else if s == e, highlighter.language.hasBlocks, head.line < lines.count, let block = blockByIndent(head.line, bottom: H) {
            guide(buffer.visualCol(Pos(block.opener, indentWidth(lines[block.opener]))), from: block.first, through: block.last)
        }

        // The minimap's lines are read first, so the highlighter ends up looking at the text on screen.
        let mini = showMinimap && !isLoading ? miniRange() : nil   // the minimap waits for the whole file
        if let mini {
            if miniRuns.count > Limits.minimapCacheRows { miniRuns.removeAll() }
            for line in mini.lines where miniRuns[line] == nil { miniRuns[line] = miniScan(line) }
        }

        var mi = matchIndex(atOrAfter: Pos(first, 0)), ei = 0
        for line in first...last {
            if wrap?.rows(line) == 0 { continue }   // folded away
            let y = rowTop(line) * ch - scrollY
            let starts = wrap?.starts(line)   // nil: the line is one row
            let rows = starts?.count ?? 1
            /// Fills the visual columns a..<b of this line, row by row when it is wrapped.
            func fill(_ a: Int, _ b: Int, _ color: UInt32) {
                guard let starts else { rect(x0 + a * cw, y, (b - a) * cw, ch, color); return }
                for k in 0..<rows {
                    let from = Int(starts[k]), to = k + 1 < rows ? Int(starts[k + 1]) : Int.max
                    let lo = max(a, from), hi = min(b, to)
                    if lo < hi { rect(x0 + (lo - from) * cw, y + k * ch, (hi - lo) * cw, ch, color) }
                }
            }
            let patchRow = patchRow(line)
            if let patchRow {
                let tint = patchRow.tint
                if tint != 0 { rect(0, y, W, rows * ch, tint) }
                if let pane {
                    let end = wrap?.rows(line) ?? 1
                    let gap = pane.indices[line] < 0 ? 0 : rows
                    if gap < end { rect(0, y + gap * ch, W, (end - gap) * ch, theme.fg & 0x00FF_FFFF | 0x0C00_0000) }
                    if let marks = pane.marks[line] {
                        for r in marks {
                            fill(buffer.visualCol(Pos(line, r.lowerBound)), buffer.visualCol(Pos(line, r.upperBound)),
                                 tint & 0x00FF_FFFF | 0x3500_0000)
                        }
                    }
                }
            } else if line == head.line && s == e && excerpt == nil { rect(0, y, W, rows * ch, theme.currentLine) }
            if let flashed, flashed.line == line {   // bright at once, then easing out
                let left = max(0, 1 - (CACurrentMediaTime() - flashed.since) / EditorView.flashTime)
                rect(0, y, W, rows * ch, theme.link & 0x00FF_FFFF | UInt32(0x66 * left * left) << 24)
            }
            if let parts = peekMarks[line] {   // the change being looked at: what of this line differs
                for r in parts { fill(buffer.visualCol(Pos(line, r.lowerBound)), buffer.visualCol(Pos(line, r.upperBound)), theme.modified & 0x00FF_FFFF | 0x5000_0000) }
            }
            while mi < matches.count && matches[mi].line == line {
                if softWrap || rendering || matches[mi].start <= (scrollX + W) / cw + 2 {
                    fill(buffer.visualCol(Pos(line, matches[mi].start)), buffer.visualCol(Pos(line, matches[mi].end)), theme.searchMatch)
                }
                mi += 1
            }
            var selectedUnits: IndexSet?
            if whitespace == .selection { selectedUnits = IndexSet() }
            if s != e && line >= s.line && line <= e.line {
                selectedUnits?.insert(integersIn: (line == s.line ? s.col : 0)..<(line == e.line ? e.col : lines.length(line)))
                let a = line == s.line ? buffer.visualCol(s) : 0
                let b = line == e.line ? buffer.visualCol(e) : buffer.visualCol(Pos(line, lines[line].count)) + 1
                fill(a, b, theme.selection)
            }
            for c in others where c.anchor != c.head && line >= c.start.line && line <= c.end.line {
                selectedUnits?.insert(integersIn: (line == c.start.line ? c.start.col : 0)..<(line == c.end.line ? c.end.col : lines.length(line)))
                let a = line == c.start.line ? buffer.visualCol(c.start) : 0
                let b = line == c.end.line ? buffer.visualCol(c.end) : buffer.visualCol(Pos(line, lines[line].count)) + 1
                fill(a, b, theme.selection)
            }
            if let (open, close) = pair {
                for (p, end) in [(open, pairEnds?.0), (close, pairEnds?.1)] where p.line == line {
                    let v = buffer.visualCol(p)
                    fill(v, end.map { buffer.visualCol($0) } ?? v + 1, end == nil ? theme.matchedBrace : theme.matchedTag)
                }
            }
            let text = softWrap ? lines[line] : highlighter.displayLine(line, lines, columns: (scrollX + W) / cw + 8)
            let backed = tokenize(line, lines, &kinds, shown: text)
            let length = lines.length(line)
            if text.count < length { maxCols = max(maxCols, length) }
            let markFrom = whitespace == .trailing ? InvisibleMarks.trailingStart(text, length: length) : 0
            if backed { rect(gutter, y, W - gutter, rows * ch, tint) }
            while ei < syntaxErrors.count && syntaxErrors[ei].start.line < line { ei += 1 }
            while ei < syntaxErrors.count && syntaxErrors[ei].start.line == line {
                let error = syntaxErrors[ei]
                ei += 1
                guard line != typingLine else { continue }
                // A wave of short steps under the columns a..<b, at least one cell wide.
                let a = buffer.visualCol(error.start), b = max(a + 1, buffer.visualCol(error.end))
                let step = max(2, Int(2 * scale)), t = max(1, Int(scale))
                for k in 0..<rows {
                    let from = starts.map { Int($0[k]) } ?? 0, to = k + 1 < rows ? Int(starts![k + 1]) : Int.max
                    let lo = max(a, from), hi = min(b, to)
                    guard lo < hi else { continue }
                    let x1 = x0 + (lo - from) * cw, x2 = x0 + (hi - from) * cw, top = y + k * ch + min(atlas.underlineY + t, ch - 2 * t)
                    var x = x1, up = false
                    while x < x2 { rect(x, top + (up ? 0 : t), min(step, x2 - x), t, theme.error); x += step; up.toggle() }
                }
            }
            let table = tableMap(line)
            let plain = table == nil && rendering && !rawLines.contains(line) && !backed   // Markdown shown without its markup
            let shown = plain ? renderedLine(line) : nil
            let map = table ?? shown?.map
            let inTable = table != nil && rendering && !rawLines.contains(line)   // a table's row without its pipes and markup
            let left = shown?.hidden ?? (inTable ? tableHidden[line] : nil)
            if plain, MarkdownRender.isRule(lines[line]) {   // --- is a rule across the text
                rect(x0, y + ch / 2, max(0, W - x0 - cw), atlas.lineThickness, theme.kinds[Int(Kind.marker.rawValue)])
                continue
            }
            // A table's ---|--- row is drawn as a rule under the header, unless the caret is on it.
            if map != nil, line != head.line, let width = tables.ruleWidth(line) {
                rect(x0, y + ch / 2, !softWrap ? width * cw : min(width * cw, W - x0), atlas.lineThickness, theme.kinds[Int(Kind.marker.rawValue)])
                maxCols = max(maxCols, width)
                continue
            }
            let linked = link?.line == line ? link?.cols : nil
            text.withUnsafeBufferPointer { l in
                var v = 0, i = 0, k = 0
                let n = l.count
                // A stretch of tinted cells — inline code — gets one backing with rounded corners. It goes
                // into `inst` where the stretch began, under its glyphs.
                var runFrom = 0, runTo = 0, runY = 0, runAt = -1
                // Ligatures: the run of joining characters being drawn, and its cells in the atlas (-1: plain).
                var joined: Int32 = -1, joinFrom = 0, joinTo = 0
                let joins = atlas.key.ligatures && map == nil
                @MainActor func closeRun() {
                    guard runAt >= 0 else { return }
                    inst.insert(contentsOf: roundedFill(runFrom, runY, runTo - runFrom, ch, tint), at: runAt)
                    runAt = -1
                }
                while i < n {
                    var c = l[i]
                    if let map { v = Int(map[i]) } else if c == 9 && whitespace == nil {
                        v = (v / tabWidth + 1) * tabWidth; i += 1; continue
                    }
                    if let left, left[i] { i += 1; continue }
                    if inTable, c == 124, kinds[i] == Kind.marker.rawValue { i += 1; continue }   // the pipe keeps its room and is not drawn
                    if let starts { while k + 1 < rows && v >= Int(starts[k + 1]) { k += 1 } }
                    let x = x0 + (v - (starts.map { Int($0[k]) } ?? 0)) * cw, yy = y + k * ch
                    if !softWrap && x > W { v += n - i; break }
                    // Two units drawn as one glyph over two cells: a surrogate pair, or a character with the selector
                    // after it that makes an emoji of it (⚠️). A wide character is one unit and two cells.
                    let pair = c & 0xFC00 == 0xD800 && i + 1 < n
                    let selected = !pair && i + 1 < n && l[i + 1] == 0xFE0F && c > 127
                    let wide = !pair && isWideUnit(c)
                    if c == 0xFE0F && i > 0 { v += 1; i += 1; continue }   // drawn with the character before it
                    let isLink = linked?.contains(i) == true
                    let kind = Int(kinds[i]), style = Kind.styles[kind], color = isLink ? theme.link : theme.kinds[kind]
                    let visible = x + 2 * cw > gutter, w = pair || wide || selected ? 2 * cw : cw
                    if plain {
                        // A list's -, * or + is a dot; a quote's > is a bar down its line.
                        if kind == Int(Kind.keyword.rawValue), c == 45 || c == 42 || c == 43 { c = 0x2022 }
                        if kind == Int(Kind.marker.rawValue), c == 62 {
                            if visible { rect(x, yy, max(2, Int(2 * scale)), ch, color) }
                            v += 1; i += 1
                            continue
                        }
                    }
                    if visible && style & Kind.tinted != 0 {
                        if runAt >= 0 && runY == yy && runTo == x { runTo = x + w } else { closeRun(); (runFrom, runTo, runY, runAt) = (x, x + w, yy, inst.count) }
                    } else {
                        closeRun()
                    }
                    if joins, i >= joinTo, c < 128, GlyphAtlas.joins[Int(c)] {
                        // One colour, one style, one row: a run that changes any of them is drawn plain.
                        var j = i + 1
                        while j < n, l[j] < 128, GlyphAtlas.joins[Int(l[j])], kinds[j] == kinds[i] { j += 1 }
                        joinFrom = i; joinTo = j; joined = -1
                        if j - i >= 2, j - i <= GlyphAtlas.ligatureLimit, linked == nil,
                           starts.map({ s in !s.contains { Int($0) > v && Int($0) < v + j - i } }) ?? true {
                            joined = atlas.ligature(l.baseAddress! + i, j - i, style: style)
                        }
                    }
                    if joined >= 0, i < joinTo {
                        if visible {
                            let cell = atlas.ligatureSlot(joined, i - joinFrom)
                            inst.append(Instance(x: Float(x), y: Float(yy), w: Float(cw), h: Float(ch), u: cell.u, v: cell.v, color: color))
                        }
                    } else if visible, whitespace != nil, let symbol = InvisibleMarks.symbol(c),
                              i >= markFrom, selectedUnits?.contains(i) != false {
                        glyph(x, yy, symbol, 0, markColor)
                    } else if c > 32 && c != 0x7F && visible { glyph(x, yy, c, pair || selected ? l[i + 1] : 0, color, style) }
                    if visible && (isLink || style & Kind.underline != 0) { rect(x, yy + atlas.underlineY, w, atlas.lineThickness, color) }
                    if visible && style & Kind.strikethrough != 0 { rect(x, yy + atlas.strikeY, w, atlas.lineThickness, color) }
                    if c == 9 { v = (v / tabWidth + 1) * tabWidth }
                    else { v += pair || wide ? 2 : 1 }
                    i += pair ? 2 : 1
                }
                closeRun()
                let end = map.map { Int($0[n]) } ?? v
                maxCols = max(maxCols, end)
                if showLineEndings, line + 1 < lines.count, i == n, n == length {
                    let x = x0 + (end - (starts.map { Int($0[rows - 1]) } ?? 0)) * cw
                    if x + cw > gutter && x < W { glyph(x, y + (rows - 1) * ch, 0x21B5, 0, markColor) }
                }
            }
            // A folded block's first line ends in a mark standing for what is hidden.
            if folds.contains(where: { $0.head == line }) {
                let (row, v) = rowOf(Pos(line, lines[line].count))
                let x = x0 + (v + 1) * cw, yy = row * ch - scrollY
                inst.append(contentsOf: roundedFill(x, yy, 3 * cw, ch, theme.fg & 0x00FF_FFFF | 0x1A00_0000))
                glyph(x + cw, yy, 0x2026, 0, theme.kinds[Int(Kind.comment.rawValue)])
            }
        }

        // Gutter goes over horizontally scrolled text.
        if excerpt == nil {
        if scrollX > 0 { rect(0, 0, gutter, H, theme.bg) }
        let rule = gutterRule, bw = max(3, Int(4 * scale)), markX = rule - bw - max(1, Int(scale))
        rect(rule, 0, max(1, Int(scale / 2)), H, theme.lineNumber & 0x00FF_FFFF | 0x5000_0000)
        for line in first...last {
            if wrap?.rows(line) == 0 { continue }
            let y = rowTop(line) * ch - scrollY, h = (wrap?.rows(line) ?? 1) * ch
            if let patch {
                guard let row = patchRow(line) else { continue }
                if scrollX > 0 && row.tint != 0 { rect(0, y, gutter, h, row.tint) }
                if row.breakBefore {
                    rect(0, y, W, max(1, Int(scale / 2)), theme.lineNumber & 0x00FF_FFFF | 0x8000_0000)
                }
                func number(_ value: Int, at column: Int) {
                    var n = value, x = gutterPad + column * cw
                    while n > 0 { glyph(x, y, UInt16(48 + n % 10), 0, theme.lineNumber); n /= 10; x -= cw }
                }
                if let pane { number(pane.old ? row.old : row.new, at: patch.digits) }
                else {
                    number(row.old, at: patch.digits)
                    number(row.new, at: patch.digits * 2 + 2)
                }
                continue
            }
            if scrollX > 0 && line == head.line && s == e { rect(0, y, gutter, h, theme.currentLine) }
            if showNumbers {
                var num = line + 1, x = gutterPad + gutterDigits * cw - cw / 2
                let color = line == head.line ? theme.fg : theme.lineNumber
                while num > 0 { glyph(x, y, UInt16(48 + num % 10), 0, color); num /= 10; x -= cw }
            }
            // The fold chevron: always on a folded block, on the others while the pointer is over the gutter.
            let folded = folds.contains { $0.head == line }
            if !folded, let colour = swatch(line) {
                // A small rounded square of that colour, a hairline round it so a pale one still shows on the page.
                let side = swatchSide(), edge = max(1, Int(scale)), r = Int(2.5 * scale)
                let x = foldX - side / 2, top = y + (ch - side) / 2
                smoothFill(x - edge, top - edge, side + 2 * edge, side + 2 * edge, r + edge, theme.fg & 0x00FF_FFFF | 0x5000_0000)
                if colour.packed >> 24 < 255 { smoothFill(x, top, side, side, r, theme.bg) }
                smoothFill(x, top, side, side, r, colour.packed)
            }
            if folded || (gutterHover && foldEnd(line) != nil) {
                let t = max(1, Int(1.3 * scale)), arm = Int(3.5 * scale), cx = foldX, cy = y + ch / 2
                let color = folded ? theme.fg & 0x00FF_FFFF | 0xB000_0000 : theme.lineNumber
                for i in 0...arm {
                    if folded {   // pointing right
                        rect(cx - arm / 2 + i, cy - arm + i, t, t, color); rect(cx - arm / 2 + i, cy + arm - i, t, t, color)
                    } else {      // pointing down
                        rect(cx - arm + i, cy - arm / 2 + i, t, t, color); rect(cx + arm - i, cy - arm / 2 + i, t, t, color)
                    }
                }
            }
            let mark = self.mark(line)
            if mark != 0 {
                let kind = mark & LineDiff.kind
                if kind != 0 {
                    // One bar down the run of changed lines, rounded where the run begins and ends.
                    let color = kind == 2 ? theme.added : theme.modified, r = bw / 2
                    let top = line == 0 || self.mark(line - 1) & LineDiff.kind != kind
                    let bottom = line + 1 >= lines.count || self.mark(line + 1) & LineDiff.kind != kind
                    rect(markX, y + (top ? r : 0), bw, h - (top ? r : 0) - (bottom ? r : 0), color)
                    for i in 0..<r {
                        let d = Double(r) - Double(i) - 0.5
                        let inset = r - Int((Double(r * r) - d * d).squareRoot().rounded())
                        if top { rect(markX + inset, y + i, bw - 2 * inset, 1, color) }
                        if bottom { rect(markX + inset, y + h - 1 - i, bw - 2 * inset, 1, color) }
                    }
                }
                // Lines that are gone: a short bar across the mark's column where they were.
                let gone = theme.error, t = max(2, Int(2 * scale))
                if mark & LineDiff.deletedAbove != 0 { rect(markX - bw, y - t / 2, 2 * bw, t, gone) }
                if mark & LineDiff.deletedBelow != 0 { rect(markX - bw, y + h - t / 2, 2 * bw, t, gone) }
            }
        }
        }

        if focused && marked == nil {
            for p in [head] + others.map(\.head) where p.line >= first && p.line <= last {
                let (row, v) = rowOf(p)
                let x = x0 + v * cw
                guard x >= gutter else { continue }
                // A bar before the character, a line under it, or a block over it.
                let thin = max(2, Int(2 * scale)), top = row * ch - scrollY
                let (y, width, height) = caretShape == .bar ? (top, thin, ch) : caretShape == .underline ? (top + ch - thin, cw, thin) : (top, cw, ch)
                if onScreen {
                    let frame = CGRect(x: CGFloat(x) / scale, y: CGFloat(y) / scale,
                                       width: CGFloat(width) / scale, height: CGFloat(height) / scale)
                        .intersection(CGRect(x: 0, y: 0, width: CGFloat(W) / scale, height: bounds.height))
                    if !frame.isEmpty { caretFrames.append(frame) }
                } else { rect(x, y, width, height, caretShape == .block ? theme.cursor & 0x00FF_FFFF | 0x6600_0000 : theme.cursor) }
            }
        }

        if let mini {
            let u = miniUnit, mx = W + 2 * u
            rect(W, 0, miniW, H, theme.bg)
            rect(W, (first * 2 * u) - mini.top, miniW, (last - first + 1) * 2 * u, theme.fg & 0x00FF_FFFF | 0x1600_0000)
            for line in mini.lines {
                let y = line * 2 * u - mini.top
                let mark = self.mark(line) & LineDiff.kind
                if mark != 0 { rect(W, y, u, 2 * u, mark == 2 ? theme.added : theme.modified) }
                for run in miniRuns[line] ?? [] {
                    rect(mx + Int(run.start) * u, y, Int(run.length) * u, u, theme.kinds[Int(run.kind)] & 0x00FF_FFFF | 0xA000_0000)
                }
            }
        }

        if pane?.old == false { rect(0, 0, max(1, Int(scale / 2)), H, theme.lineNumber & 0x00FF_FFFF | 0x9900_0000) }
        if let thumb = scrollThumb() {
            bar.fill(&inst, edge: W, thumb: (thumb.y, thumb.height), ink: theme.fg, scale: scale)
        }
        if !syntaxErrors.isEmpty {
            let tick = max(2, Int(scale) * 2)
            for error in syntaxErrors where error.start.line != typingLine {
                rect(viewW - 6 * Int(scale), inset + error.start.line * (H - inset - tick) / max(1, lines.count - 1), 5 * Int(scale), tick, theme.error)
            }
        }
        // Where the matches are in the whole file, as ticks along the right edge.
        if !matches.isEmpty {
            let tick = max(2, Int(scale) * 2)
            for i in stride(from: 0, to: matches.count, by: max(1, matches.count / Limits.scrollbarMatchTicks)) {
                rect(viewW - 6 * Int(scale), inset + matches[i].line * (H - inset - tick) / max(1, lines.count - 1), 5 * Int(scale), tick, theme.searchMatch)
            }
        }
    }

    /// Debug (MODEST_DO=bench): how long a frame takes to lay out where the caret is, across the file,
    /// and after typing a character. Milliseconds, to stderr.
    func benchmark(_ label: String) {
        func ms(_ body: () -> Void) -> Double {
            let t = DispatchTime.now().uptimeNanoseconds
            body()
            return Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6
        }
        func report(_ what: String, _ t: [Double]) {
            let line = String(format: "bench %@ %@: avg %.2f max %.2f ms (n=%d)\n", label, what, t.reduce(0, +) / Double(t.count), t.max() ?? 0, t.count)
                + (ProcessInfo.processInfo.environment["MODEST_BENCH_ALL"] != nil ? "  " + t.map { String(format: "%.1f", $0) }.joined(separator: " ") + "\n" : "")
            FileHandle.standardError.write(line.data(using: .utf8)!)
        }
        report("frame", (0..<20).map { _ in ms { build() } })
        let range = max(0, totalRows * atlas.cellH - viewH), y0 = scrollY
        report("scroll-jump", (0..<100).map { i in ms { scrollY = range / 100 * i; build() } })
        scrollY = y0
        report("scroll-smooth", (0..<100).map { i in ms { scrollY = y0 + i * 40; build() } })
        scrollY = y0
        if label == "-read" {
            let query = Searcher(SearchQuery(text: "ModestAbsentNeedle728014"))
            report("search", (0..<3).map { _ in ms { _ = query.search(buffer.lines, from: Pos(0, 0), to: buffer.end) } })
            return
        }
        report("type", (0..<20).map { _ in ms { insertText("x", replacementRange: NSRange()); build() } })
        report("newline", (0..<5).map { _ in ms { insertNewline(nil); build() } })
        report("undo", (0..<5).map { _ in ms { undo(nil); build() } })
    }

    // MARK: Scroll bar

    /// The thumb's top and height in pixels; nil when everything fits, or the minimap stands in for the bar.
    private func scrollThumb() -> (y: Int, height: Int)? {
        let content = totalRows * atlas.cellH + 4 * atlas.cellH, room = viewH - inset   // the track runs below the toolbar
        guard content > room, room > 0, !showMinimap, excerpt == nil, pane?.old != true else { return nil }
        return ScrollBar.thumb(content: content, room: room, offset: scrollY + inset, origin: inset, scale: scale).map { ($0.at, $0.length) }
    }

    private func overScrollBar(_ event: NSEvent) -> Bool {
        scrollThumb() != nil && Int(convert(event.locationInWindow, from: nil).x * scale) >= viewW - ScrollBar.reach(scale)
    }

    /// Moves the thumb so the point it was grabbed at is under the pointer.
    private func scrollDrag(_ event: NSEvent) {
        let y = Int(convert(event.locationInWindow, from: nil).y * scale), room = viewH - inset
        guard let thumb = scrollThumb(),
              let to = bar.offset(pointer: y, thumb: thumb.height, content: totalRows * atlas.cellH + 4 * atlas.cellH, room: room, origin: inset) else { return }
        scrollY = to - inset
        redraw()
    }

    // MARK: Minimap

    /// The lines the minimap shows and how far it is scrolled: a file taller than the view slides through
    /// at the pace the text scrolls, so its end reaches the bottom together with the text's.
    private func miniRange() -> (lines: ClosedRange<Int>, top: Int) {
        let lh = 2 * miniUnit, total = buffer.lines.count * lh
        let room = viewH - inset   // the minimap, too, starts below the toolbar
        let range = max(1, totalRows * atlas.cellH + 4 * atlas.cellH - room)
        let top = total <= room ? 0 : Int(Double(min(max(scrollY + inset, 0), range)) / Double(range) * Double(total - room))
        return ((top / lh)...min(buffer.lines.count - 1, (top + room) / lh), top - inset)
    }

    @discardableResult
    private func tokenize(_ line: Int, _ lines: TextLines, _ kinds: inout [UInt8], shown: [UInt16]? = nil) -> Bool {
        if let snippet {
            snippet.color(line, length: shown?.count ?? lines.length(line), into: &kinds)
            return false
        }
        if let row = patchRow(line), row.old > 0 || row.new > 0 {
            let source = patchOriginal ?? self
            let old = row.kind == 45 || (pane?.old == true && source.oldColors != nil)
            let index = pane.map { Int($0.indices[line]) } ?? line
            if let colors = old ? source.oldColors : source.newColors,
               colors.color(index, number: old ? row.old : row.new, length: shown?.count ?? lines.length(line), into: &kinds) {
                return false
            }
        }
        guard let sheetColors else { return highlighter.tokenize(line, lines, &kinds, shown: shown) }
        sheetColors.color(line, lines, shown ?? lines[line], &kinds) { [weak self] in
            self?.miniRuns.removeAll()
            self?.redraw()
        }
        return false
    }

    private func miniScan(_ line: Int) -> [MiniRun] {
        let l = highlighter.displayLine(line, buffer.lines, columns: EditorView.miniCols + 8)
        tokenize(line, buffer.lines, &kinds, shown: l)
        var runs = [MiniRun]()
        var v = 0
        for (i, c) in l.enumerated() {
            guard v < EditorView.miniCols else { break }
            if c == 9 { v = (v / tabWidth + 1) * tabWidth; continue }
            if c > 32, c != 0x7F {
                if let last = runs.last, last.kind == kinds[i], Int(last.start) + Int(last.length) == v {
                    runs[runs.count - 1].length += 1
                } else {
                    runs.append(MiniRun(start: UInt16(v), length: 1, kind: kinds[i]))
                }
            }
            v += 1
        }
        return runs
    }

    /// Puts the middle of the view where the minimap was pressed.
    private func miniScroll(_ event: NSEvent) {
        let y = Double(convert(event.locationInWindow, from: nil).y * scale) - Double(inset)
        let lh = 2 * miniUnit, ch = atlas.cellH, room = viewH - inset
        let box = Double(room / ch * lh), span = Double(min(buffer.lines.count * lh, room)) - box
        let f = span > 0 ? min(max((y - box / 2) / span, 0), 1) : 0
        scrollY = Int(f * Double(max(0, totalRows * ch + 4 * ch - room))) - inset
        redraw()
    }

    // MARK: Editing

    private func changed() {
        guard !batchingChanges else { return }
        if !isDirty { mergeBase = nil }
        caretLinesMoved()
        if link != nil || linkAsked != nil { clearLink() }
        scrollToCursor()
        if !isDirty && !reloadedMarks { buffer.clearMarks() }   // undone back to the saved text
        if searcher != nil { refreshMatches() } else { redraw() }
        onChange?()
    }

    @discardableResult
    private func edit(_ a: Pos, _ b: Pos, _ text: [UInt16], typing: Bool = false, columnEdit: Sheet.ColumnEdit? = nil) -> Pos {
        guard !isLoading, !readOnly || reloading else { NSSound.beep(); return head }   // only the start of the file is here yet, or it is not to be changed
        if peek != nil { closePeek() }   // what it shows is about to be untrue
        let before = (anchor, head)
        highlighter.willEdit(at: a, lines: buffer.lines)
        rememberBase()
        let (removed, end) = buffer.replace(a, b, with: text)
        highlighter.edited(start: a, oldEnd: b, removed: removed.count, newEnd: end, lines: buffer.lines)
        noteChange(a, b, end)
        tables.invalidate()
        // Typing within a line changes how that line is shown and no other — unless a fence opens or closes, or
        // emphasis that runs over several lines.
        func spans(_ t: [UInt16]) -> Bool { t.contains { $0 == 96 || $0 == 126 || $0 == 42 || $0 == 95 } }
        if a.line == b.line, end.line == a.line, !spans(removed), !spans(text) {
            rendered[a.line] = nil; unrendered.remove(a.line)
            swatches[a.line] = nil; plainLines.remove(a.line)
            tableHidden.removeAll(keepingCapacity: true)   // (the tables are laid out anew after any edit)
        } else {
            forgetRendered()
        }
        if !others.isEmpty {   // the other carets move with the text they stand in
            func moved(_ p: Pos) -> Pos {
                if p <= a { return p }
                if p < b { return end }
                return p.line == b.line ? Pos(end.line, end.col + p.col - b.col) : Pos(p.line + end.line - b.line, p.col)
            }
            for i in others.indices { others[i].anchor = moved(others[i].anchor); others[i].head = moved(others[i].head) }
        }
        anchor = end; head = end; goalCol = nil
        lastEdit = end
        if let savedDepth, savedDepth > undoStack.count { self.savedDepth = nil }
        if typing, group == 0, coalesce, removed.isEmpty, let last = undoStack.last, last.insertedEnd == a, text != [10] {
            undoStack[undoStack.count - 1].inserted += text
            undoStack[undoStack.count - 1].insertedEnd = end
            undoStack[undoStack.count - 1].selAfter = (end, end)
        } else {
            undoStack.append(Edit(columnEdit: columnEdit, start: a, removed: removed, inserted: text, removedEnd: b, insertedEnd: end,
                                  selBefore: before, selAfter: (end, end), group: group))
        }
        coalesce = typing
        redoStack.removeAll()
        changed()
        return end
    }

    private func miniForget(from line: Int) {
        if !miniRuns.isEmpty { miniRuns = miniRuns.filter { $0.key < line } }
    }

    // MARK: Folding

    private var foldScanner: FoldScanner { FoldScanner(lines: buffer.lines, highlighter: highlighter) }

    private func foldEnd(_ line: Int) -> Int? {
        guard snippet == nil else { return nil }
        if let known = foldEnds[line] { return known < 0 ? nil : known }
        let end = foldScanner.end(line)
        foldEnds[line] = end ?? -1
        return end
    }

    private func foldDefaults() {
        guard excerpt == nil, case .code = highlighter.language else { return }
        folds = foldScanner.defaults(imports: Settings.foldImports, comments: Settings.foldComments)
        for i in folds.indices { folds[i].automatic = true }
        if !folds.isEmpty { wrapDirty = true }
    }

    /// Changes what is folded while `line` stays where it is on screen: the text around the block being
    /// pressed must not jump, wherever the caret happens to be.
    private func refold(keeping line: Int, _ change: () -> Void) {
        let y = rowTop(line) * atlas.cellH - scrollY
        change()
        wrapDirty = true
        scrollY = rowTop(line) * atlas.cellH - y
        redraw()
    }

    private func fold(_ line: Int) {
        guard let last = foldEnd(line), !folds.contains(where: { $0.head == line }) else { return }
        var moved = false
        refold(keeping: line) {
            folds.append(Fold(head: line, last: last))
            // The caret does not stay in what is hidden.
            if head.line > line && head.line <= last { anchor = Pos(line, buffer.lines[line].count); head = anchor; moved = true }
            else if anchor.line > line && anchor.line <= last { anchor = head }
        }
        if moved { scrollToCursor() }   // folded from the keyboard deep inside a block: its first line may be off screen
    }

    private func unfold(_ line: Int) {
        guard folds.contains(where: { $0.head == line }) else { return }
        refold(keeping: line) { folds.removeAll { $0.head == line } }
    }

    /// Whatever brought the caret into a folded block — a search, a jump, an arrow key — opens it.
    private func revealCaret() {
        guard !folds.isEmpty else { return }
        let before = folds.count
        folds.removeAll { ($0.head < head.line && head.line <= $0.last) || ($0.head < anchor.line && anchor.line <= $0.last) }
        if folds.count != before { wrapDirty = true }
    }

    /// The block to fold from the caret: the one its line opens, else the innermost one around it.
    private func enclosingFold(_ from: Int) -> Int? {
        if foldEnd(from) != nil { return from }
        var line = from - 1, scanned = 0
        while line >= 0 && scanned < Limits.enclosingFoldLines {
            if let last = foldEnd(line), last >= from { return line }
            line -= 1; scanned += 1
        }
        return nil
    }

    @objc func foldCollapse(_ sender: Any?) {
        // On a block that is already folded the next one out is folded: pressing again climbs.
        var from = head.line
        while folds.contains(where: { $0.head == from }) {
            var outer = from - 1
            while outer >= 0, !(foldEnd(outer).map { $0 >= from } ?? false) { outer -= 1 }
            guard outer >= 0 else { NSSound.beep(); return }
            from = outer
        }
        guard let line = enclosingFold(from) else { NSSound.beep(); return }
        fold(line)
    }

    @objc func foldExpand(_ sender: Any?) {
        if folds.contains(where: { $0.head == head.line }) { unfold(head.line) }
    }

    @objc func foldCollapseAll(_ sender: Any?) {
        guard buffer.lines.count <= Limits.foldAllLines else { NSSound.beep(); return }
        let all = (0..<buffer.lines.count).compactMap { line in foldEnd(line).map { Fold(head: line, last: $0) } }
        if let outer = all.first(where: { $0.head < head.line && head.line <= $0.last }) { anchor = Pos(outer.head, 0); head = anchor }
        refold(keeping: head.line) { folds = all }
        scrollToCursor()
    }

    @objc func foldExpandAll(_ sender: Any?) {
        refold(keeping: head.line) { folds.removeAll() }
        scrollToCursor()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        // Under the bar the pointer is over the toolbar, not over the text.
        if convert(event.locationInWindow, from: nil).y < topInset { clearLink(); NSCursor.arrow.set(); return }
        let px = Int(convert(event.locationInWindow, from: nil).x * scale)
        let over = px < gutterW
        if EditorView.commandOnly(event) { hoverLink(at: cell(at: convert(event.locationInWindow, from: nil))) } else { clearLink() }
        if over != gutterHover { gutterHover = over; redraw() }
        // A hand over a chevron that can be pressed, an arrow over the rest of the gutter and the minimap.
        if over {
            let line = pos(for: event).line
            let pressable = abs(px - foldX) <= atlas.cellW && (foldEnd(line) != nil || folds.contains { $0.head == line } || swatch(line) != nil)
            let change = changeLine(at: convert(event.locationInWindow, from: nil), line: line)
            (pressable || change != nil ? NSCursor.pointingHand : NSCursor.arrow).set()
        } else {
            let over = overScrollBar(event)
            if over != self.bar.hover { self.bar.hover = over; redraw() }
            (px >= textW || over ? NSCursor.arrow : link != nil ? NSCursor.pointingHand : NSCursor.iBeam).set()
        }
    }

    override func mouseExited(with event: NSEvent) {
        clearLink()
        if gutterHover || bar.hover { gutterHover = false; bar.hover = false; redraw() }
    }

    // MARK: Go to Declaration

    private static func commandOnly(_ event: NSEvent) -> Bool {
        event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command
    }

    /// The character the point is over, in view coordinates; nil off the text.
    private func cell(at point: NSPoint) -> Pos? {
        let px = Int(point.x * scale), py = Int(point.y * scale)
        guard px >= gutterW, px < textW, py >= 0, py < viewH else { return nil }
        let row = (py + scrollY) / atlas.cellH
        guard py + scrollY >= 0, row < totalRows else { return nil }
        let p = pos(row: row, x: (px - gutterW + scrollX) / atlas.cellW)
        return p.col < buffer.lines[p.line].count ? p : nil
    }

    private func navigationQuery(at p: Pos) -> Navigation.Query? {
        guard !isLoading, var q = Navigation.query(buffer.lines, highlighter.language, at: p, symbol: highlighter.symbol(at: p, buffer.lines)) else { return nil }
        let place = navigationPlace?()
        q.file = place?.file
        q.folder = place?.folder
        return q
    }

    /// In Markdown, the link the position is on, when it leads to a page or to a file that is there; in YAML, an alias or its anchor.
    private func markdownLink(at p: Pos) -> (cols: Range<Int>, result: Navigation.Result)? {
        if highlighter.language == .code(.yaml) || highlighter.language == .light(.yaml) {
            return isLoading ? nil : Navigation.yaml(in: buffer.lines, at: p, file: navigationPlace?().file)
        }
        guard highlighter.language == .markdown, !isLoading, !highlighter.isCodeBlock(p.line, buffer.lines),
              let found = MarkdownLink.find(in: buffer.lines, at: p) else { return nil }
        let place = navigationPlace?()
        return Navigation.markdown(found.to, in: buffer.lines, file: place?.file, folder: place?.folder).map { (found.cols, $0) }
    }

    private func clearLink() {
        linkTicket?.cancelled = true
        linkTicket = nil
        linkAsked = nil
        if link != nil { link = nil; redraw() }
    }

    /// Asks where the name at p leads, unless that is known or being found out already; the link shows when the answer comes.
    private func hoverLink(at p: Pos?) {
        if let p, let found = markdownLink(at: p) {   // known at once: nothing to look up in the background
            if let link, link.line == p.line, link.cols == found.cols { return }
            clearLink()
            link = (p.line, found.cols, found.result)
            NSCursor.pointingHand.set()
            redraw()
            return
        }
        guard let p, let q = navigationQuery(at: p) else { clearLink(); return }
        if let link, link.line == p.line, link.cols == q.cols { return }
        if let linkAsked, linkAsked.line == p.line, linkAsked.cols == q.cols { return }
        clearLink()
        linkAsked = (p.line, q.cols)
        let ticket = Navigation.Ticket()
        linkTicket = ticket
        Navigation.resolve(q, ticket: ticket) { [weak self] result in
            guard let self, self.linkTicket === ticket, result.leadsSomewhere else { return }
            self.link = (p.line, q.cols, result)
            NSCursor.pointingHand.set()
            self.redraw()
        }
    }

    /// Goes where the name at p leads: at once when its link is showing and leads to one place; else when
    /// the places have been found — one is gone to, several are offered. On a declaration they are its usages.
    private func follow(_ p: Pos) {
        if let found = markdownLink(at: p) {
            clearLink()
            arrive(found.result, at: Pos(p.line, found.cols.lowerBound))
            return
        }
        if let link, link.line == p.line, link.cols.contains(p.col), !link.result.usages {
            clearLink()
            arrive(link.result, at: Pos(link.line, link.cols.lowerBound))
            return
        }
        guard var q = navigationQuery(at: p) else { NSSound.beep(); return }
        q.wantUsages = true
        clearLink()
        let ticket = Navigation.Ticket()
        linkTicket = ticket
        Navigation.resolve(q, ticket: ticket) { [weak self] result in
            guard let self, self.linkTicket === ticket else { return }
            self.linkTicket = nil
            self.arrive(result, at: Pos(p.line, q.cols.lowerBound))
        }
    }

    private func arrive(_ result: Navigation.Result, at p: Pos) {
        if let web = result.web {
            opened = web
            if !EditorView.debugging { NSWorkspace.shared.open(web) }   // a debug run opens no browser, it only notes the page
        } else if result.targets.count == 1 { onNavigate?(result.targets[0]) }
        else if result.targets.isEmpty { NSSound.beep() }
        else {
            let (row, v) = rowOf(p)
            let w = CGFloat(result.name.utf16.count * atlas.cellW) / scale
            onChoose?(result, NSRect(x: CGFloat(gutterW - scrollX + v * atlas.cellW) / scale, y: CGFloat(row * atlas.cellH - scrollY) / scale, width: max(w, 1), height: CGFloat(atlas.cellH) / scale))
        }
    }

    @objc func goToDeclaration(_ sender: Any?) {
        // The caret right after a name still means that name.
        for col in [head.col, head.col - 1] where col >= 0 && (markdownLink(at: Pos(head.line, col)) != nil || navigationQuery(at: Pos(head.line, col)) != nil) {
            follow(Pos(head.line, col))
            return
        }
        NSSound.beep()
    }

    /// ⌘ went down or up with the pointer standing still.
    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        // ⌥ pressed twice in a row and held, as in IDEA: until it is let go, ↑ and ↓ clone the caret.
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if flags == .option, event.keyCode == 58 || event.keyCode == 61 {
            cloning = event.timestamp - optionDown < 0.4
            optionDown = event.timestamp
        } else if !flags.contains(.option) {
            cloning = false
        } else {
            optionDown = 0
        }
        guard let window else { return }
        let at = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if EditorView.commandOnly(event), bounds.contains(at) {
            hoverLink(at: cell(at: at))
        } else if link != nil {
            clearLink()
            NSCursor.iBeam.set()
        } else {
            clearLink()
        }
    }

    /// Debug: what hovering over line:column (1-based) with ⌘ down does, and the link that came of it.
    func debugHover(line: Int, column: Int) { hoverLink(at: Pos(line - 1, column - 1)) }
    var linkSummary: String {
        (link.map { l in
            "\(l.line + 1):\(l.cols.lowerBound + 1)-\(l.cols.upperBound) -> " + (l.result.web?.absoluteString ?? (l.result.usages ? "usages" : l.result.targets.map { "\($0.url.lastPathComponent):\(($0.line ?? -1) + 1)" }.joined(separator: " ")))
        } ?? "none") + (opened.map { " opened \($0.absoluteString)" } ?? "")
    }
    private var opened: URL?   // debug: the page the last followed link was for
    static let debugging = ProcessInfo.processInfo.environment["MODEST_DUMP"] != nil || ProcessInfo.processInfo.environment["MODEST_SNAPSHOT"] != nil

    /// Debug: the folds as "3-10 14-20", how many rows there are in all and which line is at the top of the view.
    var foldSummary: String {
        folds.map { "\($0.head + 1)-\($0.last + 1)" }.joined(separator: " ") + " rows \(totalRows) top \(lineAt(row: max(0, (scrollY + inset) / max(1, atlas.cellH))).line + 1)"
    }

    /// Debug: what a click on a line's chevron does (1-based line), and a scroll to a line without moving the caret.
    /// A real click on the chevron or the upper half of the deletion mark, sent through the event queue.
    func debugClick(_ line: Int, deletion: Bool = false) {
        guard let window else { return }
        let y = CGFloat(rowTop(line - 1) * atlas.cellH - scrollY + (deletion ? -1 : atlas.cellH / 2)) / scale
        let x = deletion ? gutterRule - atlas.cellW / 2 : foldX
        let at = convert(NSPoint(x: CGFloat(x) / scale, y: y), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let e = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
        }
        Trace.mark("click posted, line \(line)")
    }

    func debugFold(_ line: Int) {
        let t = DispatchTime.now().uptimeNanoseconds
        if folds.contains(where: { $0.head == line - 1 }) { unfold(line - 1) } else { fold(line - 1) }
        let t1 = DispatchTime.now().uptimeNanoseconds
        build()
        let t2 = DispatchTime.now().uptimeNanoseconds
        Trace.mark(String(format: "fold line %d: %.1f ms, next frame %.1f ms", line, Double(t1 - t) / 1e6, Double(t2 - t1) / 1e6))
    }
    func debugScroll(toLine line: Int) { scrollY = rowTop(line - 1) * atlas.cellH - inset; redraw() }

    // MARK: Syntax errors

    /// Asks the tree for its errors a moment from now; asking again in between starts the wait over.
    private func findErrors(after delay: Double) {
        errorRequest += 1
        let request = errorRequest
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, request == self.errorRequest else { return }
            let hadErrors = !self.syntaxErrors.isEmpty
            self.syntaxErrors = self.showErrors && !self.isLoading ? self.highlighter.errors(self.buffer.lines) : []
            self.typingLine = nil   // the pause is over: the line being typed is judged like the rest
            if hadErrors || !self.syntaxErrors.isEmpty { self.redraw() }
        }
    }

    /// The error under the caret in words, else how many there are; tells the window when that changes.
    private func noteCaret() {
        guard let onCaret else { return }
        if let was = caretNoted, was.anchor == anchor, was.head == head, was.others == others.count { return }
        caretNoted = (anchor, head, others.count)
        onCaret()
    }

    /// Where the caret is, as IDEA's status bar says it: "12:34" (columns as Go to Line takes them), and what is
    /// selected — "12:34 (15 chars, 1 line break)" — or, with several carets, how many.
    var positionStatus: String {
        if !others.isEmpty { return String(localized: .statusCarets(others.count + 1)) }
        let (a, b) = selection
        var s = "\(head.line + 1):\(head.col + 1)"
        guard a != b else { return s }
        let breaks = b.line - a.line
        let chars = breaks == 0 ? b.col - a.col : buffer.lines[a.line].count - a.col + breaks + b.col + units(of: a.line + 1 ..< b.line)
        let characters = String(localized: .statusCharacters(chars))
        if breaks > 0 {
            let newlines = String(localized: .statusBreaks(breaks))
            s += String(localized: .statusMultiline(characters, newlines))
        } else {
            s += String(localized: .statusSelection(characters))
        }
        return s
    }

    /// The UTF-16 units of whole lines, kept for the next call: a selection dragged or extended a line further
    /// costs that line, not all of them again (the lines of a whole 30 MB file take 1.4 ms to add up).
    private var spanUnits: (lines: Range<Int>, units: Int, edits: Int)?
    private func units(of r: Range<Int>) -> Int {
        let lines = buffer.lines
        func sum(_ a: Int, _ b: Int) -> Int { var u = 0; for l in a..<b { u += lines.length(l) }; return u }
        func rise(_ from: Int, _ to: Int) -> Int { to >= from ? sum(from, to) : -sum(to, from) }   // the units from line `from` to line `to`
        let u: Int
        if let c = spanUnits, c.edits == buffer.edits,
           abs(r.lowerBound - c.lines.lowerBound) + abs(r.upperBound - c.lines.upperBound) < r.count {
            u = c.units + rise(c.lines.upperBound, r.upperBound) - rise(c.lines.lowerBound, r.lowerBound)
        } else {
            u = sum(r.lowerBound, r.upperBound)
        }
        spanUnits = (r, u, buffer.edits)
        return u
    }

    private func noteErrorStatus() {
        let shown = syntaxErrors.filter { $0.start.line != typingLine }
        let here = shown.first { $0.start.line == head.line && head.col >= $0.start.col && head.col <= max($0.end.col, $0.start.col + 1) }
        let status = here?.message ?? (shown.isEmpty ? nil : shown.count >= SyntaxError.displayLimit
            ? String(localized: .statusErrorLimit(shown.count))
            : String(localized: .statusErrors(shown.count)))
        if status != errorStatus {
            errorStatus = status
            onErrorStatus?()
        }
    }

    @objc func nextError(_ sender: Any?) {
        guard let error = syntaxErrors.first(where: { $0.start > head }) ?? syntaxErrors.first else { NSSound.beep(); return }
        typingLine = nil
        recordJump()
        jump(to: error.start)
    }

    @objc func previousError(_ sender: Any?) {
        guard let error = syntaxErrors.last(where: { $0.start < head }) ?? syntaxErrors.last else { NSSound.beep(); return }
        typingLine = nil
        recordJump()
        jump(to: error.start)
    }

    /// Debug: the errors as "12:3 Missing "}"".
    /// What does not parse, in order, for the toolbar's list.
    var errorList: [(line: Int, column: Int, message: String)] {
        syntaxErrors.filter { $0.start.line != typingLine }.map { ($0.start.line, $0.start.col, $0.message) }
    }

    var errorSummary: String {
        syntaxErrors.filter { $0.start.line != typingLine }.map { "\($0.start.line + 1):\($0.start.col + 1) \($0.message)" }.joined(separator: " | ")
    }

    // MARK: Changes

    private func mark(_ line: Int) -> UInt8 {
        // Only against git: a file that is not under version control shows no change marks at all.
        if let m = baselineMarks, m.count == buffer.lines.count { return m[line] }
        return 0
    }

    // MARK: Change peek

    private func changeLine(at point: NSPoint, line: Int) -> Int? {
        let x = Int(point.x * scale)
        guard patch == nil, x < gutterW, x >= gutterRule - 3 * atlas.cellW / 2 else { return nil }
        // The red stroke straddles the boundary. Its upper half belongs to the deletion too.
        let next = line + 1
        if next < buffer.lines.count, mark(next) & LineDiff.deletedAbove != 0,
           abs(rowTop(next) * atlas.cellH - scrollY - Int(point.y * scale)) <= Int(3 * scale) { return next }
        return mark(line) == 0 ? nil : line
    }

    private var peek: ChangePeek?
    private var peekHunk: LineDiff.Hunk?
    private var peekMarks = [Int: [Range<Int>]]()   // in the text itself: the parts of the changed lines that differ

    /// The changes against the baseline, and which of them `line` belongs to: the run it is in, or the lines
    /// that are gone from just above it (below it, at the end of the file).
    private func change(at line: Int) -> (all: [LineDiff.Hunk], index: Int)? {
        guard let baseline, buffer.lines.count < Limits.changePreviewLines, baseline.count < Limits.changePreviewLines else { return nil }
        let all = LineDiff.hunks(old: baseline, new: buffer.lines)
        let index = all.firstIndex { $0.new.contains(line) } ?? all.firstIndex { $0.new.isEmpty && $0.new.lowerBound == line }
            ?? all.firstIndex { $0.new.isEmpty && $0.new.lowerBound == line + 1 && line + 1 == buffer.lines.count }
        return index.map { (all, $0) }
    }

    /// A click on a change mark: the lines as they were, over the text under the change. A second click closes it.
    func showChange(at line: Int) {
        let was = peekHunk
        closePeek()
        guard let baseline, let (all, index) = change(at: line) else { return }
        let hunk = all[index]
        if let was, was.new == hunk.new, was.old == hunk.old { return }
        let parts = WordDiff.fragments(old: baseline[hunk.old], new: buffer.lines[hunk.new])
        for (i, ranges) in parts.new.enumerated() where !ranges.isEmpty { peekMarks[hunk.new.lowerBound + i] = ranges }
        // The old lines are an editor of their own over the committed text: the same glyphs, the same colours.
        var old: EditorView?
        if !hunk.old.isEmpty {
            let shown = hunk.old.lowerBound..<min(hunk.old.upperBound, hunk.old.lowerBound + ChangePeek.most)
            var marks = [Int: [Range<Int>]]()
            for (i, ranges) in parts.old.enumerated() where !ranges.isEmpty { marks[hunk.old.lowerBound + i] = ranges }
            old = EditorView.excerpt(of: baseline, shown, language: highlighter.language, marks: marks, limit: max(200, CGFloat(textW - gutterW) / scale - 24))
        }
        let view = ChangePeek(text: old, lines: baseline[hunk.old], theme: theme)
        view.onAction = { [weak self] action in self?.peekDo(action) }
        addSubview(view)
        peek = view
        peekHunk = hunk
        placePeek()
        redraw()
    }

    func closePeek() {
        guard peek != nil else { return }
        peek?.removeFromSuperview()
        peek = nil
        peekHunk = nil
        peekMarks.removeAll()
        redraw()
    }

    /// Under the last line of the change, moving with the text; over the change when there is no room under it.
    private func placePeek() {
        guard let peek, let hunk = peekHunk else { return }
        let ch = atlas.cellH, count = buffer.lines.count
        let under = hunk.new.upperBound < count ? rowTop(hunk.new.upperBound) * ch : totalRows * ch
        var y = CGFloat(under - scrollY) / scale + 2
        if y + peek.frame.height > bounds.height {
            let over = CGFloat(rowTop(min(hunk.new.lowerBound, count - 1)) * ch - scrollY) / scale - 2 - peek.frame.height
            if over >= 0 { y = over }
        }
        let origin = NSPoint(x: CGFloat(gutterW) / scale + 2, y: y)
        if peek.frame.origin != origin { peek.setFrameOrigin(origin) }
    }

    private func peekDo(_ action: ChangePeek.Action) {
        guard let baseline, let hunk = peekHunk else { return }
        let old = baseline[hunk.old]
        switch action {
        case .copy:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(old.map { String(decoding: $0, as: UTF16.self) }.joined(separator: "\n"), forType: .string)
            closePeek()
        case .rollback:
            let lines = buffer.lines, text = Array(old.joined(separator: [10]))
            if hunk.new.isEmpty {   // lines that are gone come back where they were
                if hunk.new.lowerBound < lines.count { edit(Pos(hunk.new.lowerBound, 0), Pos(hunk.new.lowerBound, 0), text + [10]) }
                else { let end = Pos(lines.count - 1, lines[lines.count - 1].count); edit(end, end, [10] + text) }
            } else if hunk.old.isEmpty {   // lines that were not there go, with the line break that held them
                if hunk.new.upperBound < lines.count { edit(Pos(hunk.new.lowerBound, 0), Pos(hunk.new.upperBound, 0), []) }
                else if hunk.new.lowerBound > 0 { edit(Pos(hunk.new.lowerBound - 1, lines[hunk.new.lowerBound - 1].count), Pos(lines.count - 1, lines[lines.count - 1].count), []) }
                else { edit(Pos(0, 0), Pos(lines.count - 1, lines[lines.count - 1].count), []) }
            } else {
                edit(Pos(hunk.new.lowerBound, 0), Pos(hunk.new.upperBound - 1, lines[hunk.new.upperBound - 1].count), text)
            }
            closePeek()
        case .previous, .next:
            guard let (all, index) = change(at: min(hunk.new.lowerBound, buffer.lines.count - 1)) else { return }
            let to = action == .next ? index + 1 : index - 1
            guard all.indices.contains(to) else { NSSound.beep(); return }
            let line = min(all[to].new.lowerBound, buffer.lines.count - 1)
            goTo(line: line + 1, column: 1)
            showChange(at: line)
        }
    }

    /// Debug: the peek as "lines 4-5 | <the old lines>", and its actions by name.
    /// The block the line opens or closes where no bracket or tag by the caret says so: the lines indented deeper than
    /// it, below an opener or above a closer. A line opens one in a language of brackets only when it ends with the
    /// bracket (a statement going on over indented lines is not a block); it closes one when it begins with the closing
    /// bracket, tag or word. Downwards only as far as the screen shows — the top key of a long file is not followed to
    /// its end on every frame.
    private func blockByIndent(_ line: Int, bottom: Int) -> (opener: Int, first: Int, last: Int)? {
        let lines = buffer.lines, text = lines[line], indent = indentWidth(text), language = highlighter.language
        guard indent < text.count, text.count <= Limits.indexedColorUnits else { return nil }
        let start = Array(text[indent..<min(text.count, indent + 4)])
        var closes = start.first == 125 || start.first == 93 || start.first == 41 || start.starts(with: [60, 47])   // } ] ) </
        if let word = language.blockEndWord.map({ Array($0.utf16) }), start.starts(with: word), start.count == word.count || !isWordUnit(start[word.count]) { closes = true }
        if closes {
            var above = line - 1, scanned = 0, deeper = false
            while above >= 0, scanned < Limits.enclosingFoldLines {
                let l = lines[above], w = indentWidth(l)
                if w < l.count {
                    if w == indent { return deeper ? (above, above + 1, line - 1) : nil }
                    if w < indent { return nil }
                    deeper = true
                }
                above -= 1; scanned += 1
            }
            return nil
        }
        var end = text.count
        while end > indent, text[end - 1] == 32 || text[end - 1] == 9 { end -= 1 }
        let tail = text[end - 1]
        if language.usesBraces, tail != 123 && tail != 91 && tail != 40 { return nil }                       // { [ (
        if language.isMarkup, start.first != 60 || start.starts(with: [60, 33]) || start.starts(with: [60, 63]) { return nil }   // <  not <! <?
        var last = line, below = line + 1
        while below < lines.count, rowTop(below) * atlas.cellH - scrollY < bottom {
            let l = lines[below], w = indentWidth(l)
            if w < l.count {
                if w <= indent { break }
                last = below
            }
            below += 1
        }
        return last > line ? (line, line + 1, last) : nil
    }

    /// Debug: the guide of the last frame built — the lines it runs down and its column.
    private(set) var guideSummary = ""
    /// Debug: the two brackets or the two tag names marked in the last frame — "2:3-9 7:5-11".
    private(set) var pairSummary = ""
    var peekSummary: String {
        guard let peek, let hunk = peekHunk else { return "" }
        let marks = peekMarks.keys.sorted().map { line in "\(line + 1):" + peekMarks[line]!.map { "\($0.lowerBound)-\($0.upperBound)" }.joined(separator: ",") }.joined(separator: " ")
        return "lines \(hunk.new.lowerBound + 1)..<\(hunk.new.upperBound + 1) at \(Int(peek.frame.minX)),\(Int(peek.frame.minY)) \(Int(peek.frame.width))x\(Int(peek.frame.height)) | \(peek.summary) | \(marks)"
    }
    func debugPeek(_ action: String) {
        switch action {
        case "rollback": peekDo(.rollback)
        case "copy": peekDo(.copy)
        case "next": peekDo(.next)
        case "previous": peekDo(.previous)
        default: closePeek()
        }
    }

    /// The file as committed (nil: not in git), to mark changes against.
    func setBaseline(_ lines: TextLines?) {
        closePeek()
        baseline = lines
        baselineMarks = nil
        if lines == nil { diffRequest += 1; redraw() } else { compare(after: 0) }
    }

    /// The right click's menu, made as it opens.
    var contextMenu: (() -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        guard excerpt == nil, let menu = contextMenu?() else { return nil }
        window?.makeFirstResponder(self)
        let p = pos(for: event), (s, e) = selection
        if anchor == head || p < s || !(p < e) {   // outside the selection: the menu is about where it was opened
            others.removeAll()
            anchor = p; head = p
            onCaret?()
            redraw()
        }
        return menu
    }

    /// Diffs against the baseline off the main thread, a moment after the last edit.
    private func compare(after delay: Double) {
        diffRequest += 1
        let request = diffRequest
        guard let baseline, buffer.lines.count < Limits.diffLines, baseline.count < Limits.diffLines else { baselineMarks = nil; return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, request == self.diffRequest else { return }
            let lines = self.buffer.lines
            Git.queue.async {
                let marks = LineDiff.marks(old: baseline, new: lines)
                DispatchQueue.main.async {
                    guard request == self.diffRequest, marks.count == self.buffer.lines.count else { return }
                    self.baselineMarks = marks
                    // The initial folds were chosen before Git finished. Respect manual folds.
                    if self.folds.contains(where: \.automatic) {
                        let keep = self.folds.filter { fold in
                            !fold.automatic || !marks[fold.head...fold.last].contains(where: { $0 != 0 })
                        }
                        if keep.count != self.folds.count {
                            self.refold(keeping: self.place.top) { self.folds = keep }
                        }
                    }
                    self.onComparison?()
                    self.redraw()
                }
            }
        }
    }

    /// The text start...oldEnd became start...newEnd: until the diff catches up, those lines count as changed.
    private func noteChange(_ start: Pos, _ oldEnd: Pos, _ newEnd: Pos) {
        sheetColors?.invalidate(from: start.line)
        if let scope = searchScope {
            searchScope = SearchScope.adjust(scope, start: start, oldEnd: oldEnd, newEnd: newEnd)
        }
        miniForget(from: start.line)
        foldEnds.removeAll()
        let foldCount = folds.count
        if !folds.isEmpty {
            // Folds below the edit move with their lines; one the edit reaches into opens.
            let shift = newEnd.line - oldEnd.line
            folds = folds.compactMap { f in
                if f.last < start.line || (f.head == start.line && shift == 0 && oldEnd.line == start.line) { return f }
                if f.head > oldEnd.line { return Fold(head: f.head + shift, last: f.last + shift, automatic: f.automatic) }
                return nil
            }
        }
        // Markdown tables and fences can change the width of untouched lines.
        if foldCount != folds.count || highlighter.language == .markdown {
            wrapDirty = true
        } else if !wrapDirty, let wrapStore {
            if oldEnd.line != newEnd.line && wrapStore.cols != wrapColumns {
                wrapDirty = true   // the line number gutter changed width
            } else {
                wrapStore.replace(start.line...oldEnd.line, through: newEnd.line, lines: buffer.lines)
            }
        }
        // Errors below the edit move with their lines; those in it are gone until the tree is asked again.
        if !syntaxErrors.isEmpty {
            let shift = newEnd.line - oldEnd.line
            syntaxErrors = syntaxErrors.compactMap { e in
                if e.start.line < start.line { return e }
                if e.start.line <= oldEnd.line { return nil }
                return SyntaxError(start: Pos(e.start.line + shift, e.start.col), end: Pos(e.end.line + shift, e.end.col), message: e.message)
            }
        }
        typingLine = newEnd.line
        findErrors(after: 0.5)
        guard baseline != nil else { return }
        if var m = baselineMarks, oldEnd.line < m.count {
            var fresh = [UInt8](repeating: 2, count: newEnd.line - start.line + 1)
            fresh[0] = m[start.line] & LineDiff.kind == 0 ? m[start.line] | 1 : m[start.line]
            m.replaceSubrange(start.line...oldEnd.line, with: fresh)
            baselineMarks = m
        }
        compare(after: 0.15)
    }

    private func isChanged(_ line: Int) -> Bool { mark(line) != 0 }

    @objc func nextConflict(_ sender: Any?) { jumpConflict(forward: true) }
    @objc func previousConflict(_ sender: Any?) { jumpConflict(forward: false) }

    private func jumpConflict(forward: Bool) {
        let lines = buffer.lines, edits = buffer.edits, source = ObjectIdentifier(buffer)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let starts = ConflictMarkers.starts(in: lines)
            DispatchQueue.main.async { [weak self] in
                guard let self, ObjectIdentifier(buffer) == source, buffer.edits == edits, window != nil else { return }
                let line = forward ? starts.first { $0 > head.line } ?? starts.first
                                   : starts.last { $0 < head.line } ?? starts.last
                guard let line else { NSSound.beep(); return }
                goTo(line: line + 1, column: 1)
            }
        }
    }

    @objc func nextChange(_ sender: Any?) {
        var line = head.line
        while line < buffer.lines.count && isChanged(line) { line += 1 }
        while line < buffer.lines.count && !isChanged(line) { line += 1 }
        guard line < buffer.lines.count else { NSSound.beep(); return }
        recordJump()
        jump(to: Pos(line, indentWidth(buffer.lines[line])))
    }

    @objc func previousChange(_ sender: Any?) {
        var line = head.line
        while line >= 0 && isChanged(line) { line -= 1 }
        while line >= 0 && !isChanged(line) { line -= 1 }
        guard line >= 0 else { NSSound.beep(); return }
        while line > 0 && isChanged(line - 1) { line -= 1 }
        recordJump()
        jump(to: Pos(line, indentWidth(buffer.lines[line])))
    }

    /// Debug: the changed lines as "12m 13a 20d".
    var changeSummary: String {
        (0..<buffer.lines.count).compactMap { i in
            let m = mark(i)
            guard m != 0 else { return nil }
            return "\(i + 1)" + (m & 3 == 1 ? "m" : m & 3 == 2 ? "a" : "") + (m & LineDiff.deletedAbove != 0 ? "^" : "") + (m & LineDiff.deletedBelow != 0 ? "v" : "")
        }.joined(separator: " ")
    }

    private func select(_ a: Pos, _ h: Pos) {
        anchor = a; head = h
        if !undoStack.isEmpty { undoStack[undoStack.count - 1].selAfter = (a, h) }
        changed()
    }

    private func insert(_ text: [UInt16], typing: Bool = false) {
        let (s, e) = selection
        edit(s, e, text, typing: typing && s == e)
    }

    private func undoOnce(pushRedo: Bool) {
        rememberBase()
        guard let e = undoStack.popLast() else { return }
        highlighter.willEdit(at: e.start, lines: buffer.lines)
        let undone = buffer.replace(e.start, e.insertedEnd, with: e.removed)
        highlighter.edited(start: e.start, oldEnd: e.insertedEnd, removed: undone.removed.count, newEnd: undone.end, lines: buffer.lines)
        noteChange(e.start, e.insertedEnd, undone.end)
        tables.invalidate()
        forgetRendered()
        (anchor, head) = e.selBefore
        if let edit = e.columnEdit { ((focusProxy as? GridCanvas)?.source as? Sheet)?.shift(edit, undo: true) }
        if pushRedo { redoStack.append(e) }
        coalesce = false; goalCol = nil
        changed()
    }

    @objc func undo(_ sender: Any?) {
        guard !readOnly else { NSSound.beep(); return }
        unmarkText()
        guard let top = undoStack.last else { return }
        others = []
        guard top.group != 0 else { undoOnce(pushRedo: true); return }
        // What one command did at several carets comes back in one step, carets and all.
        var first = top
        while let e = undoStack.last, e.group == top.group { first = e; undoOnce(pushRedo: true) }
        if let (main, rest) = first.caretsBefore { (anchor, head, goalCol) = (main.anchor, main.head, main.goal); others = rest }
        changed()
    }

    @objc func redo(_ sender: Any?) {
        guard !readOnly else { NSSound.beep(); return }
        guard let top = redoStack.last else { return }
        others = []
        guard top.group != 0 else { redoOnce(); return }
        var last = top
        while let e = redoStack.last, e.group == top.group { last = e; redoOnce() }
        if let (main, rest) = last.caretsAfter { (anchor, head, goalCol) = (main.anchor, main.head, main.goal); others = rest }
        changed()
    }

    private func redoOnce() {
        guard let e = redoStack.popLast() else { return }
        highlighter.willEdit(at: e.start, lines: buffer.lines)
        rememberBase()
        let redone = buffer.replace(e.start, e.removedEnd, with: e.inserted)
        highlighter.edited(start: e.start, oldEnd: e.removedEnd, removed: redone.removed.count, newEnd: redone.end, lines: buffer.lines)
        noteChange(e.start, e.removedEnd, redone.end)
        tables.invalidate()
        forgetRendered()
        (anchor, head) = e.selAfter
        if let edit = e.columnEdit { ((focusProxy as? GridCanvas)?.source as? Sheet)?.shift(edit, undo: false) }
        undoStack.append(e)
        coalesce = false; goalCol = nil
        changed()
    }

    @objc func cut(_ sender: Any?) {
        copy(sender)
        removeCopied()
    }

    /// Cut's half that changes the text: the selection goes, or the caret's whole line when nothing is selected.
    func removeCopied() {
        eachCaret { if anchor != head { insert([]) } else { deleteLine(nil) } }
    }

    /// What Copy puts on the clipboard. With nothing selected, the whole caret line (as IDEA does). Several
    /// carets give a line each, in the order they stand in the text.
    var copiedText: String {
        let (s, e) = selection
        if let pane {
            if s == e, others.isEmpty { return pane.indices[head.line] < 0 ? "" : String(decoding: buffer.lines[head.line] + [10], as: UTF16.self) }
            if others.isEmpty { return String(decoding: pane.text(from: s, to: e), as: UTF16.self) }
            let parts = carets.sorted { $0.start < $1.start }.compactMap { caret -> [UInt16]? in
                if caret.start != caret.end { return pane.text(from: caret.start, to: caret.end) }
                return pane.indices[caret.head.line] < 0 ? nil : buffer.lines[caret.head.line]
            }
            return String(decoding: Array(parts.joined(separator: [10])), as: UTF16.self)
        }
        var text = s != e ? buffer.text(s, e) : buffer.lines[head.line] + [10]
        if !others.isEmpty {
            text = Array(carets.sorted { $0.start < $1.start }.map { $0.anchor != $0.head ? buffer.text($0.start, $0.end) : buffer.lines[$0.head.line] }.joined(separator: [10]))
        }
        return String(decoding: text, as: UTF16.self)
    }

    @objc func copy(_ sender: Any?) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(copiedText, forType: .string)
    }

    @objc func paste(_ sender: Any?) {
        if let str = NSPasteboard.general.string(forType: .string) { paste(text: str) }
    }

    /// As many lines as there are carets go one to each; anything else goes whole to every caret.
    func paste(text str: String) {
        let parts = str.split(separator: "\n", omittingEmptySubsequences: false)
        guard !others.isEmpty, parts.count == others.count + 1 else { eachCaret { insert(Array(str.utf16)) }; return }
        var next = 0
        eachCaret { insert(Array(parts[next].utf16)); next += 1 }
    }

    override func selectAll(_ sender: Any?) { move(buffer.end, select: true, from: Pos(0, 0)) }

    private func tableMap(_ line: Int) -> [Int32]? {
        guard highlighter.language == .markdown else { return nil }
        return tables.map(for: line, in: buffer.lines, isCode: { [highlighter, buffer] in highlighter.isCodeBlock($0, buffer.lines) },
                          hidden: { self.hiddenInTable($0) })
    }

    /// A table's row shown without its markup: what is left out of it. The row with a caret is as written.
    private func hiddenInTable(_ line: Int) -> [Bool]? {
        guard rendering, !rawLines.contains(line), !buffer.lines[line].isEmpty else { return nil }
        highlighter.tokenize(line, buffer.lines, &renderKinds)
        let mask = MarkdownRender.hidden(buffer.lines[line], kinds: renderKinds, fence: false)
        tableHidden[line] = mask
        return mask
    }

    // MARK: Colours in the gutter

    private func swatch(_ line: Int) -> ColorLiteral.Found? {
        if let known = swatches[line] { return known }
        guard case .code(let language) = highlighter.language, !isLoading, !plainLines.contains(line), line < buffer.lines.count else { return nil }
        guard !buffer.lines.indexed || buffer.lines.length(line) <= Limits.indexedColorUnits, let found = ColorLiteral.find(in: buffer.lines[line], language), foldEnd(line) == nil else { plainLines.insert(line); return nil }
        swatches[line] = found
        return found
    }

    /// The square it is drawn in, in pixels: as wide as the chevron's slot, in the middle of the line's first row.
    private func swatchSide() -> Int { min(atlas.cellH - 2 * max(2, Int(3 * scale)), Int(Double(atlas.cellW) * 1.6)) }

    /// A click on the square: the system's colour panel, set to the colour; what is picked there is written
    /// back over the literal, in the form it had. One Undo takes back the whole visit to the panel.
    private func pickColor(line: Int) {
        guard let found = swatch(line) else { return }
        groups += 1
        picking = (line, groups)
        let panel = NSColorPanel.shared
        panel.showsAlpha = true
        panel.isContinuous = true
        panel.setTarget(nil)   // (set again below: assigning the colour must not come back as a pick)
        panel.color = found.color
        panel.setTarget(self)
        panel.setAction(#selector(colorPicked(_:)))
        panel.orderFront(nil)
    }

    @objc private func colorPicked(_ sender: NSColorPanel) {
        guard let picking, window != nil, let found = swatch(picking.line), let c = sender.color.usingColorSpace(.sRGB) else { return }
        let text = ColorLiteral.text(found.form, red: c.redComponent, green: c.greenComponent, blue: c.blueComponent, alpha: c.alphaComponent)
        let units = Array(text.utf16)
        guard units != Array(buffer.lines[picking.line][found.range]) else { return }
        let caret = (anchor, head)
        group = picking.group
        edit(Pos(picking.line, found.range.lowerBound), Pos(picking.line, found.range.upperBound), units)
        group = 0
        // The caret stays where it was, moved along only if it stood after the literal on that line.
        func kept(_ p: Pos) -> Pos {
            guard p.line == picking.line, p.col >= found.range.upperBound else { return p.line == picking.line && p.col > found.range.lowerBound ? Pos(p.line, found.range.lowerBound) : p }
            return Pos(p.line, p.col + units.count - found.range.count)
        }
        select(kept(caret.0), kept(caret.1))
    }

    /// Debug: the colours in the gutter as "3 #111917 | 9 #d4dfcc24", and a colour picked for a line.
    var swatchSummary: String {
        (0..<buffer.lines.count).compactMap { line in swatch(line).map { "\(line + 1) " + String(decoding: buffer.lines[line][$0.range], as: UTF16.self) } }.joined(separator: " | ")
    }
    func debugPick(line: Int, red: Double, green: Double, blue: Double, alpha: Double) {
        guard swatch(line) != nil else { return }
        if picking?.line != line { groups += 1; picking = (line, groups) }   // (one visit to the panel, as a click begins one)
        let panel = NSColorPanel()   // not the shared one: a test does not put a panel on the screen
        panel.color = NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
        colorPicked(panel)
    }

    // MARK: Markdown without its markup

    /// Where a line's characters stand when they are not simply one after another: a table's row, or a line
    /// shown without its markup.
    private func columnMap(_ line: Int) -> [Int32]? {
        tableMap(line) ?? renderedLine(line)?.map
    }

    /// A line's kinds, one for each of its units: what the editor colours it by. For the page a Markdown file is
    /// shown as — a code block there is coloured exactly as its lines are here.
    func kinds(ofLine line: Int) -> [UInt8] {
        guard line < buffer.lines.count else { return [] }
        var out = [UInt8]()
        tokenize(line, buffer.lines, &out)
        return Array(out.prefix(buffer.lines[line].count))
    }

    /// Markdown shown without its markup in the editor itself, the line with the caret as written. No longer how a
    /// Markdown file is rendered — that is a page now (`Page`), in the editor's place — and off unless a test asks.
    static var inlineMarkdown = false
    private var rendering: Bool { Self.inlineMarkdown && renderMarkdown && highlighter.language == .markdown && !isLoading }

    private func forgetRendered() {
        swatches.removeAll(keepingCapacity: true)
        plainLines.removeAll(keepingCapacity: true)
        tableHidden.removeAll(keepingCapacity: true)
        rendered.removeAll(keepingCapacity: true)
        unrendered.removeAll(keepingCapacity: true)
    }

    /// What of the line is left out and where the rest stands; nil for a line shown as written — one with a
    /// caret in it, one inside a code block, one with no markup.
    private func renderedLine(_ line: Int) -> MarkdownRender.Line? {
        guard rendering, !rawLines.contains(line), line < buffer.lines.count else { return nil }
        if let known = rendered[line] { return known }
        if unrendered.contains(line) { return nil }
        let l = buffer.lines[line]
        var made: MarkdownRender.Line?
        if !l.isEmpty {
            highlighter.tokenize(line, buffer.lines, &renderKinds)
            let code = highlighter.isCodeBlock(line, buffer.lines)
            let first = l.firstIndex { $0 != 32 } ?? 0
            let fence = code && (l[first] == 96 || l[first] == 126) && renderKinds[first] == Kind.string.rawValue
            if !code || fence { made = MarkdownRender.line(l, kinds: renderKinds, fence: fence) }
        }
        if let made { rendered[line] = made } else { unrendered.insert(line) }
        return made
    }

    /// The carets have moved: the lines they left are shown without markup again, the ones they came to as
    /// written. With soft wrap such a line may take another number of rows.
    private func caretLinesMoved() {
        let now: Set<Int> = rendering ? Set([head.line] + others.map(\.head.line)) : []
        guard now != rawLines else { return }
        let turned = now.symmetricDifference(rawLines)
        rawLines = now
        // A table's row shown another way may change the width of its columns, in every row of the table.
        if turned.contains(where: { $0 < buffer.lines.count && buffer.lines[$0].contains(124) }) {
            tables.invalidate()
            tableHidden.removeAll(keepingCapacity: true)
            wrapDirty = true
        }
        guard let wrapStore, !wrapDirty else { return }
        for line in turned where line < buffer.lines.count { wrapStore.relayout(line, buffer.lines[line], map: columnMap(line)) }
    }

    // MARK: Search

    var selectionRange: (Pos, Pos) { selection }
    var searchIsValid: Bool { searcher?.isValid ?? true }

    /// The selection as text when it sits on one line.
    var selectedText: String? {
        let (s, e) = selection
        return s.line == e.line && s != e ? String(decoding: buffer.text(s, e), as: UTF16.self) : nil
    }

    func setSearch(_ query: SearchQuery?, scope: (Pos, Pos)?) {
        searcher = query.flatMap { $0.text.isEmpty ? nil : Searcher($0) }
        searchScope = scope
        refreshMatches()
    }

    private func refreshMatches() {
        if let scope = searchScope { searchScope = (buffer.clamp(scope.0), buffer.clamp(scope.1)) }
        searchProgress?.cancel()
        searchProgress = nil
        pendingDirection = nil
        let lines = buffer.lines, start = searchScope?.0 ?? Pos(0, 0), end = searchScope?.1 ?? buffer.end
        if lines.indexed, let searcher, searcher.isValid {
            let progress = Progress(totalUnitCount: 1)
            searchProgress = progress
            matches = []
            let before = selection
            Self.searchQueue.async { [weak self] in
                guard !progress.isCancelled else { return }
                let found = searcher.search(lines, from: start, to: end, progress: progress)
                DispatchQueue.main.async {
                    guard let self, self.searchProgress === progress else { return }
                    self.searchProgress = nil
                    self.matches = found
                    if let backwards = self.pendingDirection, self.selection == before, self.currentMatch == nil {
                        self.findNext(backwards: backwards)
                    }
                    self.pendingDirection = nil
                    self.onMatchesChange?(); self.onMatchesShown?()
                    self.redraw()
                }
            }
        } else {
            matches = searcher?.search(lines, from: start, to: end) ?? []
        }
        onMatchesChange?(); onMatchesShown?()
        redraw()
    }

    /// Index of the first match starting at or after p (matches.count when there is none).
    func matchIndex(atOrAfter p: Pos) -> Int {
        var lo = 0, hi = matches.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if Pos(matches[mid].line, matches[mid].start) < p { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// The match the selection covers exactly, if any.
    var currentMatch: Int? {
        let (s, e) = selection
        let i = matchIndex(atOrAfter: s)
        guard s != e, i < matches.count, matches[i] == Match(line: s.line, start: s.col, end: e.col), e.line == s.line else { return nil }
        return i
    }

    func findNext(backwards: Bool) {
        if searching { pendingDirection = backwards; return }
        guard !matches.isEmpty else { return }
        let n = matches.count
        let at = matchIndex(atOrAfter: selection.0)
        let i: Int
        if let cur = currentMatch {
            i = (cur + (backwards ? n - 1 : 1)) % n
        } else {
            i = backwards ? (at + n - 1) % n : at % n
        }
        let m = matches[i]
        let y = rowOf(Pos(m.line, m.start)).row * atlas.cellH
        if y < scrollY + inset || y + atlas.cellH > scrollY + viewH { scrollY = y - viewH / 3 }   // off screen: bring it a third down
        move(Pos(m.line, m.end), select: true, from: Pos(m.line, m.start))
        onMatchesChange?(); onMatchesShown?()
    }

    func replaceCurrent(with template: String) {
        guard searcher != nil else { return }
        if let i = currentMatch { replace(matches[i...i], with: template) }
        findNext(backwards: false)
    }

    func replaceAll(with template: String) {
        replace(matches[...], with: template)
    }

    private func replace(_ targets: ArraySlice<Match>, with template: String) {
        guard let change = searcher?.replacement(in: buffer, targets: targets, scope: searchScope, template: template) else { return }
        edit(change.start, change.end, change.text)
    }

    override func cancelOperation(_ sender: Any?) {
        if peek != nil { closePeek(); return }
        if others.isEmpty { onCancel?() } else { others = []; changed() }   // Esc: one caret again
    }

    // MARK: Several carets

    private var carets: [Caret] { others + [Caret(anchor: anchor, head: head, goal: goalCol)] }

    /// Runs a command written for one caret at each of them, top to bottom, the main one where it stands in
    /// that order. `edit` moves the waiting carets as the text before them changes, so each finds its place;
    /// the edits share a group and one Undo takes them all back. Typing goes on in the group it began.
    private func eachCaret(typing: Bool = false, mergeLines: Bool = false, _ body: () -> Void) {
        guard !others.isEmpty, !inEach else { body(); return }
        let before = (main: Caret(anchor: anchor, head: head, goal: goalCol), others: others)
        var all = (others.map { ($0, false) } + [(before.main, true)]).sorted { $0.0.start < $1.0.start }
        // Merge before editing, while the line numbers still refer to the original document.
        // Keep the unmerged carets in "before" for Undo.
        if mergeLines {
            var merged = [(Caret, Bool)]()
            for (caret, main) in all {
                if let (prior, wasMain) = merged.last, prior.lines.overlaps(caret.lines) {
                    let span = Caret(anchor: prior.start, head: max(prior.end, caret.end))
                    merged[merged.count - 1] = (span, main || wasMain)
                } else {
                    merged.append((caret, main))
                }
            }
            all = merged
        }
        let mark = undoStack.count
        if typing, coalesce, let last = undoStack.last, last.group == groups, last.group != 0 { group = groups } else { groups += 1; group = groups }
        inEach = true
        for i in all.indices {
            others = all.indices.filter { $0 != i }.map { all[$0].0 }
            (anchor, head, goalCol) = (all[i].0.anchor, all[i].0.head, all[i].0.goal)
            body()
            for (k, j) in all.indices.filter({ $0 != i }).enumerated() { all[j].0 = others[k] }
            all[i].0 = Caret(anchor: anchor, head: head, goal: goalCol)
        }
        inEach = false
        group = 0
        let main = all.first { $0.1 }!.0
        (anchor, head, goalCol) = (main.anchor, main.head, main.goal)
        others = all.filter { !$0.1 }.map(\.0)
        mergeCarets()
        if undoStack.count > mark {
            if undoStack[mark].group != (mark > 0 ? undoStack[mark - 1].group : 0) { undoStack[mark].caretsBefore = before }
            undoStack[undoStack.count - 1].caretsAfter = (Caret(anchor: anchor, head: head, goal: goalCol), others)
            coalesce = typing
        }
        scrollToCursor()
        redraw()
    }

    /// For a command reached from the menu as well as the keyboard: with several carets it runs at each.
    private func atEachCaret(_ command: Selector) -> Bool {
        guard !others.isEmpty, !inEach else { return false }
        let mergeLines = command == #selector(deleteLine(_:)) || command == #selector(joinLines(_:))
        eachCaret(mergeLines: mergeLines) { perform(command, with: nil) }
        return true
    }

    /// Carets that met become one: the same place, or selections that run into each other.
    private func mergeCarets() {
        guard !others.isEmpty else { return }
        var kept = [Caret]()
        for c in others.sorted(by: { $0.start < $1.start }) {
            let main = Caret(anchor: anchor, head: head, goal: goalCol)
            func meets(_ o: Caret) -> Bool { c.start == o.start || c.head == o.head || (c.start < o.end && o.start < c.end) }
            if meets(main) {
                if c.anchor != c.head || anchor != head {   // the main caret takes the other's selection in
                    let forward = head >= anchor, a = min(main.start, c.start), b = max(main.end, c.end)
                    (anchor, head) = forward ? (a, b) : (b, a)
                }
            } else if let last = kept.last, meets(last) {
                let forward = last.head >= last.anchor, a = min(last.start, c.start), b = max(last.end, c.end)
                kept[kept.count - 1] = Caret(anchor: forward ? a : b, head: forward ? b : a, goal: last.goal)
            } else {
                kept.append(c)
            }
        }
        others = kept
    }

    /// ⌥⇧-click: a caret there, or the one that was there gone.
    private func toggleCaret(at p: Pos) {
        if let i = others.firstIndex(where: { $0.start <= p && p <= $0.end }) {
            others.remove(at: i)
        } else if selection.0 <= p && p <= selection.1 {
            guard let last = others.popLast() else { return }   // the only caret stays
            (anchor, head, goalCol) = (last.anchor, last.head, last.goal)
        } else {
            others.append(Caret(anchor: anchor, head: head, goal: goalCol))
            anchor = p; head = p; goalCol = nil
        }
        coalesce = false
        changed()
    }

    /// ⌥-drag: on every row from where the drag began to this one, the columns between the two points —
    /// a caret with that much selected, or just a caret where the line is too short to reach.
    private func selectColumn(toRow row: Int, x: Int) {
        guard let from = columnFrom else { return }
        var made = [Caret]()
        for r in min(from.row, row)...max(from.row, row) {
            made.append(Caret(anchor: pos(row: r, x: from.x), head: pos(row: r, x: x), goal: nil))
        }
        let main = row >= from.row ? made.removeLast() : made.removeFirst()   // the caret under the pointer leads
        (anchor, head, goalCol) = (main.anchor, main.head, nil)
        others = made
        selectionStack.removeAll()
        coalesce = false
        redraw()
    }

    /// ⌥⌥ held, ↓ or ↑: one more caret under the lowest (over the highest), in the main caret's column.
    /// The other arrow takes the last of them back.
    private func cloneCaret(_ step: Int) {
        let all = carets
        let against = all.filter { step > 0 ? $0.head.line < head.line : $0.head.line > head.line }
        if !against.isEmpty, all.count - against.count == 1 {   // they were cloned the other way: one fewer
            let gone = step > 0 ? against.map(\.head).min()! : against.map(\.head).max()!
            others.removeAll { $0.head == gone }
        } else {
            let edge = step > 0 ? all.map(\.head).max()! : all.map(\.head).min()!
            let (row, _) = rowOf(edge), v = goalCol ?? rowOf(head).1
            guard row + step >= 0, row + step < totalRows else { return }
            let p = pos(row: row + step, x: v)
            if goalCol == nil { goalCol = v }
            others.append(Caret(anchor: p, head: p, goal: v))
            mergeCarets()
        }
        coalesce = false
        changed()
    }

    private func word(at p: Pos) -> (Pos, Pos)? {
        let l = buffer.lines[p.line]
        var a = p.col, b = p.col
        while a > 0 && isWordUnit(l[a - 1]) { a -= 1 }
        while b < l.count && isWordUnit(l[b]) { b += 1 }
        return a < b ? (Pos(p.line, a), Pos(p.line, b)) : nil
    }

    /// Where `needle` (within one line) is found next from `p` on, going round the end of the file once.
    private func occurrence(of needle: [UInt16], from p: Pos) -> Pos? {
        let n = buffer.lines.count
        func stands(_ l: [UInt16], _ col: Int) -> Bool {
            guard l[col] == needle[0], l[col..<col + needle.count].elementsEqual(needle) else { return false }
            return !wholeWords || ((col == 0 || !isWordUnit(l[col - 1])) && (col + needle.count == l.count || !isWordUnit(l[col + needle.count])))
        }
        for k in 0...n {
            let line = (p.line + k) % n, l = buffer.lines[line]
            guard l.count >= needle.count else { continue }
            var col = k == 0 ? p.col : 0
            let stop = k == n ? min(p.col, l.count - needle.count + 1) : l.count - needle.count + 1
            while col < stop {
                if stands(l, col) { return Pos(line, col) }
                col += 1
            }
        }
        return nil
    }

    /// IDEA's Add Selection for Next Occurrence: first the word at the caret, then one more caret on the next
    /// place the selected text stands at.
    @objc func addNextOccurrence(_ sender: Any?) {
        let (s, e) = selection
        if s == e {
            guard others.isEmpty, let (a, b) = word(at: head) else { NSSound.beep(); return }
            move(b, select: true, from: a)
            wholeWords = true
            return
        }
        guard s.line == e.line else { NSSound.beep(); return }
        let needle = buffer.text(s, e)
        var from = e
        for _ in 0...others.count {
            guard let at = occurrence(of: needle, from: from) else { break }
            let end = Pos(at.line, at.col + needle.count)
            if at != s, !others.contains(where: { $0.start == at }) {
                others.append(Caret(anchor: anchor, head: head, goal: goalCol))
                anchor = at; head = end; goalCol = nil
                coalesce = false
                scrollToCursor()
                changed()
                return
            }
            from = end
        }
        NSSound.beep()   // every one of them is selected already
    }

    /// The occurrence added last is let go; the one before it leads again.
    @objc func unselectOccurrence(_ sender: Any?) {
        guard let last = others.popLast() else { NSSound.beep(); return }
        (anchor, head, goalCol) = (last.anchor, last.head, last.goal)
        scrollToCursor()
        changed()
    }

    @objc func selectAllOccurrences(_ sender: Any?) {
        var (s, e) = selection
        if s == e { guard let w = word(at: head) else { NSSound.beep(); return }; (s, e) = w; wholeWords = true }
        guard s.line == e.line else { NSSound.beep(); return }
        let needle = buffer.text(s, e)
        var found = [Caret](), from = e
        while let at = occurrence(of: needle, from: from), at != s, !found.contains(where: { $0.start == at }) {
            from = Pos(at.line, at.col + needle.count)
            found.append(Caret(anchor: at, head: from, goal: nil))
        }
        anchor = s; head = e
        others = found
        coalesce = false
        changed()
    }

    /// Debug: the carets as "3:5 4:5-4:9", the main one last; steps "add:L:C", "column:L:C:L:C", "clone:1", "clone:-1".
    var caretSummary: String {
        carets.map { c in "\(c.start.line + 1):\(c.start.col + 1)" + (c.anchor != c.head ? "-\(c.end.line + 1):\(c.end.col + 1)" : "") }.joined(separator: " ")
    }
    func debugCarets(_ step: String) {
        let n = step.split(separator: ":").dropFirst().compactMap { Int($0) }
        if step.hasPrefix("add:"), n.count == 2 { toggleCaret(at: buffer.clamp(Pos(n[0] - 1, n[1] - 1))) }
        if step.hasPrefix("clone:"), n.count == 1 { cloneCaret(n[0]) }
        if step.hasPrefix("column:"), n.count == 4 {
            let a = rowOf(buffer.clamp(Pos(n[0] - 1, 0))).0, b = rowOf(buffer.clamp(Pos(n[2] - 1, 0))).0
            columnFrom = (a, n[1] - 1)
            selectColumn(toRow: b, x: n[3] - 1)
            columnFrom = nil
        }
    }

    // MARK: Cursor movement

    private func move(_ p: Pos, select: Bool, from newAnchor: Pos? = nil, keepGoal: Bool = false) {
        if !inEach { others = []; wholeWords = false }   // a jump, a click, a search: one caret again
        head = buffer.clamp(p)
        if let newAnchor { anchor = newAnchor } else if !select { anchor = head }
        caretLinesMoved()
        selectionStack.removeAll()
        if !keepGoal { goalCol = nil }
        coalesce = false
        scrollToCursor()
        redraw()
    }

    private func charClass(_ c: UInt16) -> Int {
        if c == 32 || c == 9 { return 0 }
        return isWordUnit(c) ? 1 : 2
    }

    private func left(_ p: Pos) -> Pos {
        if p.col == 0 { return p.line > 0 ? Pos(p.line - 1, buffer.lines[p.line - 1].count) : p }
        let l = buffer.lines[p.line]
        return Pos(p.line, p.col - (p.col > 1 && l[p.col - 1] & 0xFC00 == 0xDC00 ? 2 : 1))
    }
    private func right(_ p: Pos) -> Pos {
        let l = buffer.lines[p.line]
        if p.col >= l.count { return p.line + 1 < buffer.lines.count ? Pos(p.line + 1, 0) : p }
        return Pos(p.line, p.col + (l[p.col] & 0xFC00 == 0xD800 && p.col + 1 < l.count ? 2 : 1))
    }
    private func wordLeft(_ p: Pos) -> Pos {
        if p.col == 0 { return left(p) }
        let l = buffer.lines[p.line]
        var c = p.col
        while c > 0 && charClass(l[c - 1]) == 0 { c -= 1 }
        if c > 0 { let k = charClass(l[c - 1]); while c > 0 && charClass(l[c - 1]) == k { c -= 1 } }
        return Pos(p.line, c)
    }
    private func wordRight(_ p: Pos) -> Pos {
        let l = buffer.lines[p.line]
        if p.col >= l.count { return right(p) }
        var c = p.col
        while c < l.count && charClass(l[c]) == 0 { c += 1 }
        if c < l.count { let k = charClass(l[c]); while c < l.count && charClass(l[c]) == k { c += 1 } }
        return Pos(p.line, c)
    }
    /// Up and down go by screen rows, so a wrapped line is walked through row by row.
    private func vertical(_ delta: Int, select: Bool) {
        let (row, x) = rowOf(head)
        let goal = goalCol ?? x
        goalCol = goal
        var target = row + delta
        if let pane {
            // Aligned gaps and continuation rows belonging only to the other pane have no caret.
            let step = delta.signum()
            while step != 0, target >= 0, target < totalRows {
                let (line, sub) = lineAt(row: target)
                if pane.indices[line] >= 0, sub < (wrap?.starts(line)?.count ?? 1) { break }
                target += step
            }
        }
        if target < 0 { move(Pos(0, 0), select: select, keepGoal: true); return }
        if target >= totalRows { move(buffer.end, select: select, keepGoal: true); return }
        move(pos(row: target, x: goal), select: select, keepGoal: true)
    }
    private var lineStart: Pos {   // first non-blank, then column 0
        let l = buffer.lines[head.line]
        var c = 0
        while c < l.count && (l[c] == 32 || l[c] == 9) { c += 1 }
        return Pos(head.line, head.col == c ? 0 : c)
    }
    private var lineEnd: Pos { Pos(head.line, buffer.lines[head.line].count) }
    private var pageLines: Int { max(1, (viewH - inset) / atlas.cellH - 1) }

    override func moveLeft(_ sender: Any?) { move(anchor != head ? selection.0 : left(head), select: false) }
    override func moveRight(_ sender: Any?) { move(anchor != head ? selection.1 : right(head), select: false) }
    override func moveLeftAndModifySelection(_ sender: Any?) { move(left(head), select: true) }
    override func moveRightAndModifySelection(_ sender: Any?) { move(right(head), select: true) }
    override func moveUp(_ sender: Any?) { vertical(-1, select: false) }
    override func moveDown(_ sender: Any?) { vertical(1, select: false) }
    override func moveUpAndModifySelection(_ sender: Any?) { vertical(-1, select: true) }
    override func moveDownAndModifySelection(_ sender: Any?) { vertical(1, select: true) }
    override func moveWordLeft(_ sender: Any?) { move(wordLeft(head), select: false) }
    override func moveWordRight(_ sender: Any?) { move(wordRight(head), select: false) }
    override func moveWordLeftAndModifySelection(_ sender: Any?) { move(wordLeft(head), select: true) }
    override func moveWordRightAndModifySelection(_ sender: Any?) { move(wordRight(head), select: true) }
    override func moveToLeftEndOfLine(_ sender: Any?) { move(lineStart, select: false) }
    override func moveToRightEndOfLine(_ sender: Any?) { move(lineEnd, select: false) }
    override func moveToLeftEndOfLineAndModifySelection(_ sender: Any?) { move(lineStart, select: true) }
    override func moveToRightEndOfLineAndModifySelection(_ sender: Any?) { move(lineEnd, select: true) }
    override func moveToBeginningOfLine(_ sender: Any?) { move(lineStart, select: false) }
    override func moveToEndOfLine(_ sender: Any?) { move(lineEnd, select: false) }
    override func moveToBeginningOfLineAndModifySelection(_ sender: Any?) { move(lineStart, select: true) }
    override func moveToEndOfLineAndModifySelection(_ sender: Any?) { move(lineEnd, select: true) }
    override func moveToBeginningOfParagraph(_ sender: Any?) { move(Pos(head.line, 0), select: false) }
    override func moveToEndOfParagraph(_ sender: Any?) { move(lineEnd, select: false) }
    override func moveToBeginningOfDocument(_ sender: Any?) { move(Pos(0, 0), select: false) }
    override func moveToEndOfDocument(_ sender: Any?) { move(buffer.end, select: false) }
    override func moveToBeginningOfDocumentAndModifySelection(_ sender: Any?) { move(Pos(0, 0), select: true) }
    override func moveToEndOfDocumentAndModifySelection(_ sender: Any?) { move(buffer.end, select: true) }
    override func scrollToBeginningOfDocument(_ sender: Any?) { move(Pos(0, 0), select: false) }
    override func scrollToEndOfDocument(_ sender: Any?) { move(buffer.end, select: false) }
    override func pageUp(_ sender: Any?) { vertical(-pageLines, select: false) }
    override func pageDown(_ sender: Any?) { vertical(pageLines, select: false) }
    override func scrollPageUp(_ sender: Any?) { vertical(-pageLines, select: false) }
    override func scrollPageDown(_ sender: Any?) { vertical(pageLines, select: false) }
    override func pageUpAndModifySelection(_ sender: Any?) { vertical(-pageLines, select: true) }
    override func pageDownAndModifySelection(_ sender: Any?) { vertical(pageLines, select: true) }

    // MARK: Deleting, newline, indent

    private func delete(to p: Pos) {
        if anchor != head { insert([]) } else if p != head { edit(min(p, head), max(p, head), []) }
    }

    override func deleteBackward(_ sender: Any?) {
        var p = left(head)
        let l = buffer.lines[head.line]
        // Inside the indent, step back one indent unit.
        if head.col >= indentUnit, head.col % indentUnit == 0, !l[..<head.col].contains(where: { $0 != 32 }) {
            p = Pos(head.line, head.col - indentUnit)
        }
        delete(to: p)
    }
    override func deleteForward(_ sender: Any?) { delete(to: right(head)) }
    override func deleteWordBackward(_ sender: Any?) { delete(to: wordLeft(head)) }
    override func deleteWordForward(_ sender: Any?) { delete(to: wordRight(head)) }
    override func deleteToBeginningOfLine(_ sender: Any?) { delete(to: head.col == 0 ? left(head) : Pos(head.line, 0)) }
    override func deleteToEndOfLine(_ sender: Any?) { delete(to: head == lineEnd ? right(head) : lineEnd) }

    /// Tabs or spaces and how many, from how the file is indented; the language's habit when it is not.
    private func detectIndent() {
        var tabs = 0, steps = [Int: Int](), prev = 0
        for i in 0..<min(Limits.indentSampleLines, buffer.lines.count) {
            let l = buffer.lines.display(i, columns: 128)
            let w = indentWidth(l)
            guard w < l.count else { continue }
            if l[0] == 9 { tabs += 1; prev = 0; continue }
            if w > prev { steps[w - prev, default: 0] += 1 }
            prev = w
        }
        let step = steps.filter { $0.key == 2 || $0.key == 3 || $0.key == 4 || $0.key == 8 }.max { ($0.value, -$0.key) < ($1.value, -$1.key) }
        useTabs = tabs > 0 ? tabs >= (step?.value ?? 0) : step == nil && highlighter.codeLanguage(at: 0, buffer.lines)?.prefersTabs == true
        indentUnit = step?.key ?? highlighter.language.indent
    }

    /// The new line keeps the indent of the one it came from, goes one level in after an opening bracket
    /// (a closing one right behind the caret gets a line of its own) or a block's ":", and one level out
    /// after a Python statement that ends its block.
    override func insertNewline(_ sender: Any?) {
        let (s, e) = selection
        let l = buffer.lines[s.line]
        var w = 0
        while w < s.col && (l[w] == 32 || l[w] == 9) { w += 1 }
        var indent = Array(l[..<w])
        var p = s.col
        while p > w && l[p - 1] == 32 { p -= 1 }
        let prev: UInt16 = p > 0 ? l[p - 1] : 0
        let endLine = buffer.lines[e.line]
        let next: UInt16 = e.col < endLine.count ? endLine[e.col] : 0
        let code = highlighter.codeLanguage(at: s.line, buffer.lines)
        let live = p == 0 || !highlighter.isInert(at: Pos(s.line, p - 1), buffer.lines)   // not in a string or a comment
        if live, prev == 123 || prev == 91 || prev == 40 || (prev == 58 && (code == .yaml || code == .python)) {
            let inner = indent + indentText
            if (prev == 123 && next == 125) || (prev == 91 && next == 93) || (prev == 40 && next == 41) {
                edit(s, e, [10] + inner + [10] + indent)
                let c = Pos(s.line + 1, inner.count)
                select(c, c)
                return
            }
            indent = inner
        } else if live, code == .python, e.col == endLine.count, !indent.isEmpty {
            let word = String(decoding: l[w...].prefix { isWordUnit($0) }, as: UTF16.self)
            if ["return", "pass", "break", "continue", "raise"].contains(word) {
                indent.removeLast(indent.last == 9 ? 1 : min(indentUnit, indent.count))
            }
        }
        edit(s, e, [10] + indent)
    }

    override func insertTab(_ sender: Any?) {
        let (s, e) = selection
        if s.line != e.line { shiftLines(1); return }
        insert(useTabs ? [9] : [UInt16](repeating: 32, count: indentUnit - buffer.visualCol(s) % indentUnit))
    }

    override func insertBacktab(_ sender: Any?) { shiftLines(-1) }

    private func shiftLines(_ delta: Int) {
        let (s, e) = selection
        let first = selectedLines.lowerBound, last = selectedLines.upperBound
        var text = [UInt16]()
        var headDelta = 0
        for i in first...last {
            var l = buffer.lines[i]
            if delta > 0 {
                if !l.isEmpty { l.insert(contentsOf: indentText, at: 0) }
            } else if l.first == 9 {
                l.removeFirst()
            } else {
                var n = 0
                while n < indentUnit && n < l.count && l[n] == 32 { n += 1 }
                l.removeFirst(n)
            }
            if i == head.line { headDelta = l.count - buffer.lines[i].count }
            if i > first { text.append(10) }
            text += l
        }
        let single = s == e, col = max(0, head.col + headDelta), line = head.line
        guard text != buffer.text(Pos(first, 0), Pos(last, buffer.lines[last].count)) else { return }
        let end = edit(Pos(first, 0), Pos(last, buffer.lines[last].count), text)
        if single { let c = Pos(line, col); select(c, c) } else { select(Pos(first, 0), end) }
    }

    // MARK: Line commands (bound in Keymap)

    private var selectedLines: ClosedRange<Int> { Caret(anchor: anchor, head: head).lines }

    private func lineText(_ r: ClosedRange<Int>) -> [UInt16] {
        buffer.text(Pos(r.lowerBound, 0), Pos(r.upperBound, buffer.lines[r.upperBound].count))
    }

    private func wordRange(at p: Pos) -> (Pos, Pos)? {
        let l = buffer.lines[p.line]
        var a = p.col
        if a == l.count || !isWordUnit(l[a]) { a -= 1 }
        guard a >= 0, a < l.count, isWordUnit(l[a]) else { return nil }
        var b = a
        while a > 0 && isWordUnit(l[a - 1]) { a -= 1 }
        while b < l.count && isWordUnit(l[b]) { b += 1 }
        return (Pos(p.line, a), Pos(p.line, b))
    }

    @objc func duplicateLine(_ sender: Any?) {
        if atEachCaret(#selector(duplicateLine(_:))) { return }
        let (s, e) = selection
        if s != e {
            let end = edit(e, e, buffer.text(s, e))
            select(e, end)
        } else {
            let l = buffer.lines[s.line]
            edit(Pos(s.line, l.count), Pos(s.line, l.count), [10] + l)
            let c = Pos(s.line + 1, s.col)
            select(c, c)
        }
    }

    @objc func deleteLine(_ sender: Any?) {
        if atEachCaret(#selector(deleteLine(_:))) { return }
        let r = selectedLines, col = head.col
        if r.upperBound + 1 < buffer.lines.count {
            edit(Pos(r.lowerBound, 0), Pos(r.upperBound + 1, 0), [])
        } else if r.lowerBound > 0 {
            edit(Pos(r.lowerBound - 1, buffer.lines[r.lowerBound - 1].count), Pos(r.upperBound, buffer.lines[r.upperBound].count), [])
        } else {
            edit(Pos(0, 0), buffer.end, [])
        }
        let c = buffer.clamp(Pos(min(r.lowerBound, buffer.lines.count - 1), col))
        select(c, c)
    }

    @objc func moveLineUp(_ sender: Any?) { moveLines(-1) }
    @objc func moveLineDown(_ sender: Any?) { moveLines(1) }

    private func moveLines(_ d: Int) {
        let r = selectedLines, a0 = anchor, h0 = head
        if d < 0 {
            guard r.lowerBound > 0 else { return }
            let above = buffer.lines[r.lowerBound - 1]
            edit(Pos(r.lowerBound - 1, 0), Pos(r.upperBound, buffer.lines[r.upperBound].count), lineText(r) + [10] + above)
        } else {
            guard r.upperBound + 1 < buffer.lines.count else { return }
            let below = buffer.lines[r.upperBound + 1]
            edit(Pos(r.lowerBound, 0), Pos(r.upperBound + 1, below.count), below + [10] + lineText(r))
        }
        select(shifted(a0, by: d), shifted(h0, by: d))
    }

    /// A whole-line selection can end just beyond the last row after a move.
    private func shifted(_ p: Pos, by delta: Int) -> Pos {
        let line = p.line + delta
        return line >= buffer.lines.count ? buffer.end : buffer.clamp(Pos(line, p.col))
    }

    @objc func moveStatementUp(_ sender: Any?) { moveStatement(down: false) }
    @objc func moveStatementDown(_ sender: Any?) { moveStatement(down: true) }

    /// Swaps the construct the caret is in (a statement, a function, a JSON member, a list item) with its
    /// neighbour, whatever lines each takes; the commas between list members stay where they were. Where
    /// the tree offers no such pair it is the plain line move.
    private func moveStatement(down: Bool) {
        let sel = selectedLines, l = buffer.lines[sel.lowerBound]
        let w = indentWidth(l)
        var end = l.count
        while end > w, [32, 9, 44, 59].contains(l[end - 1]) { end -= 1 }
        guard end > w, let (own, other) = highlighter.statement(onLine: sel.lowerBound, content: w..<end, down: down, buffer.lines),
              own.contains(sel.upperBound) else { moveLines(down ? 1 : -1); return }
        let top = down ? own : other, bottom = down ? other : own
        var upper = Array(buffer.lines[bottom]), lower = Array(buffer.lines[top])
        let gap = Array(buffer.lines[(top.upperBound + 1)..<bottom.lowerBound])
        func comma(_ block: [[UInt16]]) -> Bool { block[block.count - 1].last == 44 }
        func setComma(_ block: inout [[UInt16]], _ on: Bool) {
            if on { block[block.count - 1].append(44) } else { block[block.count - 1].removeLast() }
        }
        let first = comma(lower), second = comma(upper)
        if first != second { setComma(&upper, first); setComma(&lower, second) }
        var text = [UInt16]()
        for (i, line) in (upper + gap + lower).enumerated() {
            if i > 0 { text.append(10) }
            text += line
        }
        let a0 = anchor, h0 = head
        let d = down ? other.upperBound - own.upperBound : other.lowerBound - own.lowerBound
        edit(Pos(top.lowerBound, 0), Pos(bottom.upperBound, buffer.lines[bottom.upperBound].count), text)
        select(shifted(a0, by: d), shifted(h0, by: d))
    }

    @objc func startNewLine(_ sender: Any?) {
        if atEachCaret(#selector(startNewLine(_:))) { return }
        move(lineEnd, select: false)
        insertNewline(sender)
    }

    @objc func startNewLineBefore(_ sender: Any?) {
        if atEachCaret(#selector(startNewLineBefore(_:))) { return }
        let line = head.line, l = buffer.lines[line]
        let indent = Array(l[..<indentWidth(l)])
        edit(Pos(line, 0), Pos(line, 0), indent + [10])
        let c = Pos(line, indent.count)
        select(c, c)
    }

    /// Joins the caret line with the next one (or every selected line), collapsing the indent between them to one space.
    @objc func joinLines(_ sender: Any?) {
        if atEachCaret(#selector(joinLines(_:))) { return }
        let (s, e) = selection
        let last = max(s.line + 1, e.line)
        guard last < buffer.lines.count else { return }
        func trimmedEnd(_ line: [UInt16]) -> Int {
            var end = line.count
            while end > 0 && (line[end - 1] == 32 || line[end - 1] == 9) { end -= 1 }
            return end
        }

        // Replace the intervening text once, leaving the first prefix and last suffix intact.
        let start = trimmedEnd(buffer.lines[s.line])
        var middle = [UInt16]()
        for i in (s.line + 1)..<last {
            let line = buffer.lines[i], lead = indentWidth(line)
            guard lead < line.count else { continue }
            if start > 0 || !middle.isEmpty { middle.append(32) }
            middle += line[lead..<trimmedEnd(line)]
        }
        let at = Pos(s.line, start + middle.count)
        let tail = buffer.lines[last], lead = indentWidth(tail)
        if at.col > 0 && lead < tail.count { middle.append(32) }
        edit(Pos(s.line, start), Pos(last, lead), middle)
        select(at, at)
    }

    /// The comment markers that apply on `line`: those of the file's language, or in Markdown of the
    /// fenced block the line is in — and <!-- --> for Markdown's own text.
    private func commentMarkers(_ line: Int) -> (line: [UInt16]?, block: (open: [UInt16], close: [UInt16])?) {
        if let code = highlighter.codeLanguage(at: line, buffer.lines) {
            return (code.lineComment.map { Array($0.utf16) }, code.blockComment.map { (Array($0.open.utf16), Array($0.close.utf16)) })
        }
        if highlighter.language == .markdown { return (nil, (Array("<!--".utf16), Array("-->".utf16))) }
        return (highlighter.language.lineComment.map { Array($0.utf16) }, nil)
    }

    /// a..<b without its block-comment markers (and the space inside each), or nil when it is not one.
    private func uncommented(_ a: Pos, _ b: Pos, _ m: (open: [UInt16], close: [UInt16])) -> [UInt16]? {
        var t = buffer.text(a, b)
        guard t.count >= m.open.count + m.close.count, t.starts(with: m.open), t.suffix(m.close.count).elementsEqual(m.close) else { return nil }
        t.removeFirst(m.open.count); t.removeLast(m.close.count)
        if t.first == 32 { t.removeFirst() }
        if t.last == 32 { t.removeLast() }
        return t
    }

    /// Wraps the selection in a block comment or takes one off it. Without a selection it is the comment
    /// around the caret that comes off, and otherwise the line's text that is wrapped.
    @objc func toggleBlockComment(_ sender: Any?) {
        var (s, e) = selection
        guard let m = commentMarkers(s.line).block else { NSSound.beep(); return }
        if s == e, let (a, b) = highlighter.comment(at: s, buffer.lines), let inner = uncommented(a, b, m) {
            let end = edit(a, b, inner)
            let c = s.line == a.line ? buffer.clamp(Pos(a.line, max(a.col, s.col - m.open.count - 1))) : min(buffer.clamp(s), end)
            select(c, c)
            return
        }
        let wasCaret = s == e
        if wasCaret {
            let l = buffer.lines[s.line]
            var end = l.count
            while end > 0 && (l[end - 1] == 32 || l[end - 1] == 9) { end -= 1 }
            (s, e) = (Pos(s.line, min(indentWidth(l), end)), Pos(s.line, end))
        }
        if let inner = uncommented(s, e, m) {
            let end = edit(s, e, inner)
            if wasCaret { select(end, end) } else { select(s, end) }
        } else {
            let end = edit(s, e, m.open + [32] + buffer.text(s, e) + [32] + m.close)
            if wasCaret { let c = Pos(end.line, end.col - m.close.count - 1); select(c, c) } else { select(s, end) }
        }
    }

    /// Adds or removes the language's line comment on the selected lines; with no selection the caret steps
    /// down, so repeating walks the file. The language is the one at the caret (a code block in Markdown has
    /// its own); where there are only block comments, as in Markdown's text, each line is wrapped in one.
    @objc func toggleComment(_ sender: Any?) {
        let markers = commentMarkers(selectedLines.lowerBound)
        guard let prefix = markers.line else {
            guard let m = markers.block else { NSSound.beep(); return }
            let r = selectedLines, single = anchor == head, h0 = head
            let rows: [(a: Int, b: Int)] = r.map { i in
                let l = buffer.lines[i]
                var end = l.count
                while end > 0 && (l[end - 1] == 32 || l[end - 1] == 9) { end -= 1 }
                return (min(indentWidth(l), end), end)
            }
            let content = zip(r, rows).filter { $0.1.a < $0.1.b }
            guard !content.isEmpty else { return }
            let commented = content.allSatisfy { uncommented(Pos($0.0, $0.1.a), Pos($0.0, $0.1.b), m) != nil }
            var text = [UInt16]()
            for (i, row) in zip(r, rows) {
                let l = buffer.lines[i]
                if i > r.lowerBound { text.append(10) }
                guard row.a < row.b else { text += l; continue }
                let inner = commented ? uncommented(Pos(i, row.a), Pos(i, row.b), m)! : m.open + [32] + l[row.a..<row.b] + [32] + m.close
                text += l[..<row.a] + inner + l[row.b...]
            }
            let end = edit(Pos(r.lowerBound, 0), Pos(r.upperBound, buffer.lines[r.upperBound].count), text)
            if single {
                let c = buffer.clamp(Pos(min(h0.line + 1, buffer.lines.count - 1), h0.col))
                select(c, c)
            } else {
                select(Pos(r.lowerBound, 0), end)
            }
            return
        }
        let r = selectedLines, single = anchor == head, h0 = head
        let content = r.filter { indentWidth(buffer.lines[$0]) < buffer.lines[$0].count }
        guard !content.isEmpty else { return }
        let commented = content.allSatisfy { buffer.lines[$0][indentWidth(buffer.lines[$0])...].starts(with: prefix) }
        // The caret in a /* … */ that is not behind line comments: ⌘/ takes that comment off.
        if single, !commented, let block = markers.block, let (a, b) = highlighter.comment(at: head, buffer.lines), uncommented(a, b, block) != nil {
            toggleBlockComment(sender)
            return
        }
        let column = content.map { indentWidth(buffer.lines[$0]) }.min()!
        var text = [UInt16]()
        for i in r {
            var l = buffer.lines[i]
            let w = indentWidth(l)
            if w < l.count {
                if commented {
                    l.removeSubrange(w..<(w + prefix.count))
                    if w < l.count && l[w] == 32 { l.remove(at: w) }
                } else {
                    l.insert(contentsOf: prefix + [32], at: column)
                }
            }
            if i > r.lowerBound { text.append(10) }
            text += l
        }
        let end = edit(Pos(r.lowerBound, 0), Pos(r.upperBound, buffer.lines[r.upperBound].count), text)
        if single {
            let c = buffer.clamp(Pos(min(h0.line + 1, buffer.lines.count - 1), h0.col))
            select(c, c)
        } else {
            select(Pos(r.lowerBound, 0), end)
        }
    }

    /// Upper-cases the selection (or the word at the caret), or lower-cases it when it already is upper case.
    @objc func toggleCase(_ sender: Any?) {
        if atEachCaret(#selector(toggleCase(_:))) { return }
        var (s, e) = selection
        if s == e {
            guard let w = wordRange(at: s) else { return }
            (s, e) = w
        }
        let str = String(decoding: buffer.text(s, e), as: UTF16.self)
        let end = edit(s, e, Array((str == str.uppercased() ? str.lowercased() : str.uppercased()).utf16))
        select(s, end)
    }

    /// Markdown: lines up the columns of every table in the file, as one undo step.
    @objc func reformat(_ sender: Any?) {
        guard highlighter.language == .markdown else { NSSound.beep(); return }
        let tables = MarkdownTable.format(buffer.lines).filter { Array(buffer.lines[$0.range]) != $0.lines }
        guard let first = tables.first?.range.lowerBound, let last = tables.last?.range.upperBound else { return }
        var replaced = [Int: [UInt16]]()
        for table in tables { for (offset, line) in table.lines.enumerated() { replaced[table.range.lowerBound + offset] = line } }
        var text = [UInt16]()
        for i in first...last {
            if i > first { text.append(10) }
            text += replaced[i] ?? buffer.lines[i]
        }
        let h0 = head
        edit(Pos(first, 0), Pos(last, buffer.lines[last].count), text)
        let c = buffer.clamp(h0)
        select(c, c)
    }

    /// Word, then each syntax node around it (without a tree: the line), then everything; shrinkSelection walks back.
    @objc func extendSelection(_ sender: Any?) {
        let (s, e) = selection
        let len = buffer.lines[s.line].count
        let target: (Pos, Pos)
        if s == e, let w = wordRange(at: s) {
            target = w
        } else if let node = highlighter.ranges(enclosing: s, e, buffer.lines).first(where: { $0.0 <= s && $0.1 >= e && ($0.0 != s || $0.1 != e) }) {
            target = node   // the syntax node around the selection: expression, statement, block, function…
        } else if s.line == e.line && !(s.col == 0 && e.col == len) {
            target = (Pos(s.line, 0), Pos(s.line, len))
        } else {
            target = (Pos(0, 0), buffer.end)
        }
        guard target.0 != s || target.1 != e else { return }
        let stack = selectionStack + [(anchor, head)]
        let y = scrollY
        move(target.1, select: true, from: target.0)
        scrollY = y   // selecting everything should not throw the view to the end of the file
        selectionStack = stack
    }

    @objc func shrinkSelection(_ sender: Any?) {
        guard let (a, h) = selectionStack.last else { return }
        let rest = Array(selectionStack.dropLast())
        move(h, select: true, from: a)
        selectionStack = rest
    }

    // MARK: Navigation commands

    var caret: Pos { head }

    private func recordJump() {
        onJump?(head)
    }

    func jump(to p: Pos) {
        let p = buffer.clamp(p)
        let y = rowOf(p).row * atlas.cellH
        if y < scrollY + inset || y + atlas.cellH > scrollY + viewH { scrollY = y - viewH / 3 }
        move(p, select: false)
    }

    /// A piece of text found elsewhere — line `line` (0-based), columns start..<end — chosen, and brought a third down
    /// the view when it was off screen: where Find in Files lands, in its preview and in the file it opens.
    func reveal(line: Int, start: Int, end: Int, record: Bool = true) {
        if record { recordJump() }
        let a = buffer.clamp(Pos(line, start)), b = buffer.clamp(Pos(line, end))
        let y = rowOf(a).row * atlas.cellH
        if y < scrollY + inset || y + atlas.cellH > scrollY + viewH { scrollY = max(0, y - viewH / 3) }
        move(b, select: true, from: a)
    }

    /// 1-based, as shown in the gutter.
    func goTo(line: Int, column: Int, record: Bool = true) {
        if record { recordJump() }
        jump(to: Pos(line - 1, column - 1))
        flash(head.line)
    }

    /// A jump from elsewhere lands on a line the eye has to find: the line lights up and fades in a second.
    /// The only thing here drawn frame after frame — for that long, then never again until the next jump.
    private var flashed: (line: Int, since: CFTimeInterval)?
    private static let flashTime = ProcessInfo.processInfo.environment["MODEST_FLASH"].flatMap(Double.init) ?? 1.0   // (debug: long enough to be caught in a snapshot)

    private func flash(_ line: Int) {
        guard excerpt == nil, window != nil else { return }
        flashed = (line, CACurrentMediaTime())
        drawWithScreen()   // a frame at every refresh of the screen, until it has faded
    }

    // MARK: Frames in step with the screen

    /// While the text moves by itself or under the fingers (a scroll and its glide, a jump's flash) frames come from
    /// the screen's own clock — 120 a second on a ProMotion screen, 60 on most others — each showing where the text is
    /// at that refresh. Drawn per scroll event instead, two events land in one refresh and none in the next, and the
    /// glide stutters. The link is made the first time something moves and pauses after a few refreshes with nothing
    /// to show: still text costs nothing. Typing keeps its own path, a frame at the end of the run-loop turn.
    private var frameLink: CADisplayLink?
    private var frameWanted = false, idleRefreshes = 0, fallbackArmed = false

    isolated deinit { frameLink?.invalidate() }   // a paused link never ticks to find its editor gone

    private func drawWithScreen() {
        if let peer { syncPane(peer, tracking: true) }
        frameWanted = true
        idleRefreshes = 0
        if frameLink == nil {
            // The link holds its target strongly; through a weak hop a closed tab's editor still goes away.
            let link = displayLink(target: ScreenTicks(self), selector: #selector(ScreenTicks.tick(_:)))
            link.add(to: .main, forMode: .common)
            frameLink = link
        }
        frameLink?.isPaused = false
        // Should the screen not call (a window that is not on one), the frame comes anyway, a little late.
        if !fallbackArmed {
            fallbackArmed = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self else { return }
                self.fallbackArmed = false
                if self.frameWanted { self.frameWanted = false; self.drawFrame() }
            }
        }
    }

    fileprivate func screenRefresh(_ link: CADisplayLink) {
        if let flashed {
            if CACurrentMediaTime() - flashed.since >= EditorView.flashTime { self.flashed = nil }
            frameWanted = true   // the flash's every step, and the frame without it at the end
        }
        guard frameWanted else {
            idleRefreshes += 1
            if idleRefreshes > 6 { link.isPaused = true }
            return
        }
        frameWanted = false
        drawFrame()
    }

    /// Debug: `count` scroll steps of `dy` points, at the uneven spacing a trackpad sends them (4 to 12 ms).
    func debugGlide(count: Int, dy: CGFloat) {
        var at = 0.0
        for i in 0..<count {
            at += 0.004 + Double((i * 7919) % 9) / 1000
            DispatchQueue.main.asyncAfter(deadline: .now() + at) { [weak self] in self?.scroll(dx: 0, dy: dy, precise: true) }
        }
    }

    @objc func lastEditLocation(_ sender: Any?) {
        guard let p = lastEdit else { return }
        recordJump()
        jump(to: p)
    }

    /// Walks characters from p (exclusive) in one direction, up to a bound that keeps a huge file responsive.
    private func scan(from p: Pos, forward: Bool, _ visit: (UInt16, Pos) -> Bool) {
        var line = p.line, col = p.col, budget = Limits.navigationUnits
        while budget > 0 {
            let l = buffer.lines[line]
            if forward {
                while col < l.count { if visit(l[col], Pos(line, col)) { return }; col += 1; budget -= 1 }
                line += 1
                if line >= buffer.lines.count { return }
                col = 0
            } else {
                col = min(col, l.count)
                while col > 0 { col -= 1; if visit(l[col], Pos(line, col)) { return }; budget -= 1 }
                line -= 1
                if line < 0 { return }
                col = buffer.lines[line].count
            }
            budget -= 1
        }
    }

    private static let openers: [UInt16] = [40, 91, 123], closers: [UInt16] = [41, 93, 125]

    /// The bracket enclosing p in the given direction, skipping balanced pairs on the way.
    private func enclosingBracket(from p: Pos, forward: Bool, allowUnpaired: Bool = false) -> Pos? {
        if !allowUnpaired && highlighter.language == .light(.json) && !highlighter.lightPending { return nil }
        var depth = 0, found: Pos?
        scan(from: p, forward: forward) { c, at in
            let opens = EditorView.openers.contains(c), closes = EditorView.closers.contains(c)
            guard opens || closes else { return false }
            if opens == forward { depth += 1; return false }
            if depth == 0 { found = at; return true }
            depth -= 1
            return false
        }
        return found
    }

    /// From a bracket next to the caret to its pair.
    @objc func matchingBrace(_ sender: Any?) {
        let l = buffer.lines[head.line]
        for col in [head.col, head.col - 1] where col >= 0 && col < l.count {
            let at = Pos(head.line, col)
            if let (open, close) = highlighter.bracketPair(at: at, buffer.lines) {
                recordJump()
                jump(to: at == open ? Pos(close.line, close.col + 1) : open)
                return
            }
            if highlighter.language == .light(.json) && !highlighter.lightPending { continue }
            if highlighter.isInert(at: at, buffer.lines) { continue }   // a bracket in a string pairs with nothing
            let opens = EditorView.openers.contains(l[col])
            guard opens || EditorView.closers.contains(l[col]) else { continue }
            guard let m = enclosingBracket(from: Pos(head.line, opens ? col + 1 : col), forward: opens) else { return }
            recordJump()
            jump(to: opens ? Pos(m.line, m.col + 1) : m)
            return
        }
    }

    /// Start of the enclosing block: the opening bracket where blocks are bracketed, the parent (less indented) line elsewhere.
    @objc func blockStart(_ sender: Any?) {
        if highlighter.language.usesBraces {
            guard let m = highlighter.brackets(around: head, buffer.lines)?.0 ?? enclosingBracket(from: head, forward: false) else { return }
            recordJump()
            jump(to: m)
            return
        }
        let indent = indentWidth(buffer.lines[head.line])
        var line = head.line - 1
        while line >= 0 {
            let l = buffer.lines[line], w = indentWidth(l)
            if w < l.count && w < indent { recordJump(); jump(to: Pos(line, w)); return }
            line -= 1
        }
    }

    /// End of the enclosing block: the closing bracket where blocks are bracketed, the last line at this indent or deeper elsewhere.
    @objc func blockEnd(_ sender: Any?) {
        if highlighter.language.usesBraces {
            guard let m = highlighter.brackets(around: head, buffer.lines)?.1 ?? enclosingBracket(from: head, forward: true) else { return }
            recordJump()
            jump(to: Pos(m.line, m.col + 1))
            return
        }
        let indent = indentWidth(buffer.lines[head.line])
        var last = head.line, line = head.line + 1
        while line < buffer.lines.count {
            let l = buffer.lines[line], w = indentWidth(l)
            if w < l.count {
                if w < indent { break }
                last = line
            }
            line += 1
        }
        recordJump()
        jump(to: Pos(last, buffer.lines[last].count))
    }

    // MARK: Events

    override var acceptsFirstResponder: Bool { excerpt == nil }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// What stands in this editor's place (a CSV file's table): the keys given to the editor go on to it.
    weak var focusProxy: NSView?
    override func becomeFirstResponder() -> Bool {
        if let proxy = focusProxy, proxy.window != nil, isHidden {
            DispatchQueue.main.async { [weak self] in if self?.window?.firstResponder === self { self?.window?.makeFirstResponder(proxy) } }
        }
        redraw()
        return true
    }
    override func resignFirstResponder() -> Bool { redraw(); return true }
    override func resetCursorRects() {
        guard excerpt == nil else { return }
        let mw = CGFloat(miniW) / scale
        // Not under the bar that lies over the editor's top: there the pointer is the toolbar's.
        addCursorRect(NSRect(x: 0, y: topInset, width: bounds.width - mw, height: max(0, bounds.height - topInset)), cursor: .iBeam)
        addCursorRect(NSRect(x: 0, y: 0, width: bounds.width, height: topInset), cursor: .arrow)
        if mw > 0 { addCursorRect(NSRect(x: bounds.width - mw, y: topInset, width: mw, height: max(0, bounds.height - topInset)), cursor: .arrow) }
    }

    override func keyDown(with event: NSEvent) {
        NSCursor.setHiddenUntilMouseMoves(true)
        // Shortcuts without ⌘ or ⌃ are not menu key equivalents (see Shortcut.worksFromMenu); they land here.
        if cloning, event.keyCode == 125 || event.keyCode == 126 {   // ⌥⌥ held: ↓ and ↑ clone the caret
            cloneCaret(event.keyCode == 125 ? 1 : -1)
            return
        }
        if let command = Keymap.current.command(for: event) {
            if responds(to: command.selector) {
                unmarkText()
                perform(command.selector, with: nil)
                return
            }
            // The window's command on a key the menu cannot hold (VS Code's ⌥Z, Soft Wrap).
            if NSApp.sendAction(command.selector, to: nil, from: self) { return }
        }
        interpretKeyEvents([event])
    }

    /// What the keys ask for — moving, deleting, a new line, a tab — every caret does.
    override func doCommand(by selector: Selector) {
        guard responds(to: selector) else { return }
        let name = NSStringFromSelector(selector)
        if name.hasPrefix("move") || name.hasPrefix("delete") || name.hasPrefix("insert") || name.hasPrefix("page") {
            if atEachCaret(selector) { return }
        }
        perform(selector, with: nil)
    }

    /// A press that folded, unfolded or pressed something in the gutter is not the start of a selection: the
    /// pointer moving a hair before it is let go must not select from the caret to wherever the text has moved.
    private var dragSelects = false

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        unmarkText()
        dragSelects = false
        if showMinimap, Int(convert(event.locationInWindow, from: nil).x * scale) >= textW {
            miniDrag = true
            miniScroll(event)
            return
        }
        if overScrollBar(event), let thumb = scrollThumb() {
            bar.take(pointer: Int(convert(event.locationInWindow, from: nil).y * scale), thumb: (thumb.y, thumb.height))
            scrollDrag(event)
            return
        }
        let p = pos(for: event)
        // In the gutter a click folds or opens the block that begins on that line; so does one on the "…" of a folded line.
        let point = convert(event.locationInWindow, from: nil)
        let px = Int(point.x * scale)
        if let line = changeLine(at: point, line: p.line) {
            showChange(at: line)
            return
        }
        if folds.contains(where: { $0.head == p.line }), px < gutterW || px > gutterW - scrollX + (buffer.visualCol(Pos(p.line, buffer.lines[p.line].count)) + 1) * atlas.cellW {
            unfold(p.line)
            return
        }
        if px < gutterW {
            guard patch == nil else { return }
            if abs(px - foldX) <= atlas.cellW {
                if foldEnd(p.line) != nil { fold(p.line) } else if swatch(p.line) != nil { pickColor(line: p.line) }
            }
            closePeek()
            return
        }
        closePeek()
        dragSelects = true
        let keys = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if keys == [.option, .shift] {   // one more caret, or one fewer
            toggleCaret(at: p)
            return
        }
        if keys == .option {   // a drag from here selects a column
            move(p, select: false)
            let at = convert(event.locationInWindow, from: nil)
            columnFrom = (min(max((Int(at.y * scale) + scrollY) / atlas.cellH, 0), totalRows - 1),
                          max(0, Int((Double(Int(at.x * scale) - gutterW + scrollX) / Double(atlas.cellW)).rounded())))
            return
        }
        if EditorView.commandOnly(event), event.clickCount == 1, let at = cell(at: convert(event.locationInWindow, from: nil)), markdownLink(at: at) != nil || navigationQuery(at: at) != nil {
            move(p, select: false)
            follow(at)
            return
        }
        switch event.clickCount {
        case 2:
            let l = buffer.lines[p.line]
            var a = p.col, b = p.col
            if a == l.count && a > 0 { a -= 1 }
            if a < l.count {
                let k = charClass(l[a])
                b = a
                while a > 0 && charClass(l[a - 1]) == k { a -= 1 }
                while b < l.count && charClass(l[b]) == k { b += 1 }
            }
            move(Pos(p.line, b), select: true, from: Pos(p.line, a))
        case 3:
            move(p.line + 1 < buffer.lines.count ? Pos(p.line + 1, 0) : Pos(p.line, buffer.lines[p.line].count),
                 select: true, from: Pos(p.line, 0))
        default:
            if abs(p.line - head.line) > 10 { recordJump() }
            move(p, select: event.modifierFlags.contains(.shift))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if miniDrag { miniScroll(event) } else if bar.grab != nil { scrollDrag(event) } else if columnFrom != nil {
            let at = convert(event.locationInWindow, from: nil)
            selectColumn(toRow: min(max((Int(at.y * scale) + scrollY) / atlas.cellH, 0), totalRows - 1),
                         x: max(0, Int((Double(Int(at.x * scale) - gutterW + scrollX) / Double(atlas.cellW)).rounded())))
        } else if dragSelects { move(pos(for: event), select: true) }
    }

    override func mouseUp(with event: NSEvent) {
        columnFrom = nil
        miniDrag = false
        if bar.grab != nil { bar.grab = nil; redraw() }
    }

    private var wheel = WheelAxis()   // one touch, one axis: the table's too (Scrolling.swift)

    override func scrollWheel(with event: NSEvent) {
        let (dx, dy) = wheel.deltas(of: event)
        scroll(dx: dx, dy: dy, precise: event.hasPreciseScrollingDeltas)
    }

    /// The text moves at once; it is shown at the screen's next refresh, with whatever else arrived before it.
    private func scroll(dx: CGFloat, dy: CGFloat, precise: Bool) {
        let k = precise ? scale : CGFloat(atlas.cellH)
        scrollY -= Int((dy * k).rounded())
        scrollX -= Int((dx * k).rounded())
        revealCaret()
        drawWithScreen()
    }

    @objc func zoomIn(_ sender: Any?) { Settings.fontSize += 1 }
    @objc func zoomOut(_ sender: Any?) { Settings.fontSize -= 1 }
    @objc func zoomReset(_ sender: Any?) { Settings.fontSize = 12 }

    // MARK: NSTextInputClient (ranges are relative to the cursor line)

    private func revertMarked() {
        if marked != nil { marked = nil; undoOnce(pushRedo: false) }
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        let str = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
        revertMarked()
        let u = Array(str.utf16)
        if !others.isEmpty, !inEach {
            eachCaret(typing: u.count == 1 && u != [10]) { insertText(string, replacementRange: replacementRange) }
            return
        }
        // A closing bracket typed on an empty line goes under the line that opened it.
        if u.count == 1, anchor == head, let k = EditorView.closers.firstIndex(of: u[0]), head.col > 0,
           !buffer.lines[head.line][..<head.col].contains(where: { $0 != 32 && $0 != 9 }),
           let open = enclosingBracket(from: head, forward: false, allowUnpaired: true), buffer.lines[open.line][open.col] == EditorView.openers[k], open.line < head.line {
            let l = buffer.lines[open.line]
            edit(Pos(head.line, 0), head, Array(l[..<indentWidth(l)]) + u)
            return
        }
        insert(u, typing: u.count == 1)
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let str = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
        revertMarked()
        others = []   // composing a character is done at one caret
        let u = Array(str.utf16)
        guard !u.isEmpty else { return }
        let start = selection.0
        insert(u)
        marked = (start.line, start.col, u.count)
    }

    func unmarkText() { marked = nil; inputContext?.discardMarkedText() }
    func hasMarkedText() -> Bool { marked != nil }
    func markedRange() -> NSRange { marked.map { NSRange(location: $0.col, length: $0.len) } ?? NSRange(location: NSNotFound, length: 0) }
    func selectedRange() -> NSRange {
        let (s, e) = selection
        return s.line == e.line ? NSRange(location: s.col, length: e.col - s.col) : NSRange(location: head.col, length: 0)
    }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        let l = buffer.lines[head.line]
        guard range.location != NSNotFound, range.location <= l.count else { return nil }
        let end = min(l.count, range.location + range.length)
        return NSAttributedString(string: String(decoding: l[range.location..<end], as: UTF16.self))
    }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let (row, v) = rowOf(head)
        let x = CGFloat(gutterW - scrollX + v * atlas.cellW) / scale
        let y = CGFloat(row * atlas.cellH - scrollY) / scale
        let r = convert(NSRect(x: x, y: y, width: 1, height: CGFloat(atlas.cellH) / scale), to: nil)
        return window?.convertToScreen(r) ?? .zero
    }
}

/// The display link's target: it holds its editor weakly, and lets the link go once the editor is gone.
@MainActor private final class ScreenTicks: NSObject {
    private weak var editor: EditorView?
    init(_ editor: EditorView) { self.editor = editor }
    @objc func tick(_ link: CADisplayLink) {
        if let editor { editor.screenRefresh(link) } else { link.invalidate() }
    }
}
