import AppKit
import Synchronization

/// Launch work that does not need the main thread — Metal device, pipeline, glyph atlas, the file named
/// on the command line — runs here while AppKit starts up; the main thread collects it with take*().
enum Boot {
    /// Backing scale of the main display without touching AppKit (NSScreen is main-thread only).
    static let scale: CGFloat = {
        guard let mode = CGDisplayCopyDisplayMode(CGMainDisplayID()), mode.width > 0 else { return 2 }
        return CGFloat(mode.pixelWidth) / CGFloat(mode.width)
    }()

    private static let atlas = Mutex<GlyphAtlas?>(nil)
    /// `rest` is the whole file's bytes when `buffer` holds only its start (see DocumentFile.stagedSize).
    struct File {
        let url: URL
        let buffer: TextBuffer
        let language: Language
        let tree: SyntaxTree.Preparation?
        let rest: Data?
        let encoding: FileEncoding
        let exact: Bool   // false: shown read-only (see DecodedText)
    }
    private static let file = Mutex<File?>(nil)

    // Groups, not work items: take*() is called again later (a font change asks for the atlas once more),
    // and a work item may be waited for only once.
    private static let gpuDone = DispatchGroup(), fileDone = DispatchGroup()

    private static func gpuWork() {
        _ = GPU.pipeline
        atlas.withLock { slot in
            let built = GlyphAtlas(key: .current(scale: scale), device: GPU.device)
            GPU.warmUp(built.texture)
            slot = built
        }
    }
    /// `Modest file` or `Modest folder` from a shell; Finder and `open` come through application(_:open:).
    /// What follows a "-setting" is that setting's value, not a file: `Modest -statusBar YES` opens nothing.
    static let argument: String? = {
        var value = false
        for a in CommandLine.arguments.dropFirst() {
            if value { value = false } else if a.hasPrefix("-") { value = true } else { return a }
        }
        return nil
    }()

    /// Started with nothing to open: what was open when Modest last quit.
    static let restored: (file: String?, folder: String?)? = argument == nil ? (State.initial.lastFile, State.initial.lastFolder) : nil

    private static func fileWork(_ path: String?) -> sending File? {
        guard let path else { return nil }
        let url = URL(fileURLWithPath: path)
        guard !ModelFile.binary(url), let data = try? DocumentFile.read(url),
              let (text, staged) = DocumentFile.first(of: data) else { return nil }   // not text: left for open(_:) to say so
        let buffer = text.buffer
        let language = Language(url: url, lines: buffer.lines, bytes: data.count)
        let tree: SyntaxTree.Preparation?
        if case .code(let code) = language, code != .json || (!staged && !Highlighter.largeJSON(buffer.lines)) {
            tree = SyntaxTree.Preparation(code, buffer.lines)
        } else { tree = nil }
        return File(url: url, buffer: buffer, language: language, tree: tree, rest: staged ? data : nil, encoding: text.encoding, exact: text.exact)
    }

    static func start() {
        DispatchQueue.global(qos: .userInteractive).async(group: gpuDone) { gpuWork() }
        DispatchQueue.global(qos: .userInteractive).async(group: fileDone) { file.withLock { $0 = fileWork(argument ?? restored?.file) } }
    }

    static func takeAtlas() -> GlyphAtlas? {
        gpuDone.wait()
        return atlas.withLock { $0.take() }
    }

    static func takeFile() -> File? {
        fileDone.wait()
        return file.withLock { $0.take() }
    }
}
